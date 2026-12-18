import Foundation
import os
import Testing
@testable import Sonomi

/// 決めておいた返事を順に返すモデル
private final class FakeModel: LanguageModel, @unchecked Sendable {
    enum Step { case reply(String), fail(TranslationError), hang }
    let name: String
    private let lock = NSLock()
    private var steps: [Step]
    private var _requests: [ModelRequest] = []
    private let delay: Duration

    init(_ name: String, delay: Duration = .zero, _ steps: [Step]) {
        (self.name, self.delay, self.steps) = (name, delay, steps)
    }

    var requests: [ModelRequest] { lock.withLock { _requests } }

    func reply(to request: ModelRequest) async throws -> ModelReply {
        let step: Step = lock.withLock {
            _requests.append(request)
            return steps.isEmpty ? .fail(.badResponse) : steps.removeFirst()
        }
        try await Task.sleep(for: delay)
        switch step {
        case .reply(let text): return ModelReply(text: text, model: name)
        case .fail(let error): throw error
        case .hang:
            try await Task.sleep(for: .seconds(60))
            throw TranslationError.timedOut
        }
    }
}

struct TranslationEngineTests {
    private let sheet = LyricSheet(title: "Song", artist: "Singer", lyrics: [
        LyricLine(id: 0, time: 0, text: ""),
        LyricLine(id: 1, time: 5, text: "I walk this empty street tonight"),
        LyricLine(id: 3, time: 8, text: "You were always on my mind"),
        LyricLine(id: 4, time: 11, text: "Nothing ever lasts for long here"),
    ])

    private func json(_ lines: [Int: String]) -> String {
        let items = lines.map { "{\"id\":\($0.key),\"text\":\"\($0.value)\"}" }.joined(separator: ",")
        return "{\"reading\":{\"story\":\"s\",\"voice\":\"v\",\"phrases\":[]},\"lines\":[\(items)]}"
    }

    private var good: String { json([1: "誰もいない夜道を歩く", 3: "いつも君を想っていた", 4: "ここでは何も長く続かない"]) }

    /// 先頭を良いモデル、残りを予備として訳す
    private func run(_ models: [any LanguageModel],
                     patience: Duration = .seconds(30)) async throws -> [LyricsTranslationEngine.Translation] {
        var results: [LyricsTranslationEngine.Translation] = []
        for try await result in LyricsTranslationEngine(best: [models[0]], backups: Array(models.dropFirst()))
            .translations(of: sheet, to: "ja", patience: patience) { results.append(result) }
        return results
    }

    @Test func returnsTranslationsByLineID() async throws {
        let model = FakeModel("best", [.reply(good)])
        let results = try await run([model])
        #expect(results.count == 1)
        #expect(results[0].isBest && results[0].model == "best")
        #expect(results[0].lines[3] == "いつも君を想っていた")
        #expect(results[0].lines[0] == nil)
        #expect(model.requests.count == 1)
    }

    @Test func repairsOnlyTheBrokenLines() async throws {
        let model = FakeModel("best", [.reply(json([1: "誰もいない夜道を歩く", 3: "いつも君を想っていた"])),
                                       .reply(json([4: "ここでは何も長く続かない", 1: "触らない"]))])
        let results = try await run([model])
        #expect(results[0].lines == [1: "誰もいない夜道を歩く", 3: "いつも君を想っていた", 4: "ここでは何も長く続かない"])
        #expect(results[0].isBest)
        #expect(model.requests.count == 2)
        #expect(model.requests[1].input.contains("→ ???"))
    }

    @Test func doesNotAskAgainOverADroppedInterjection() async throws {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            LyricLine(id: 1, time: 0, text: "I said, ooh, I'm blinded by the lights"),
            LyricLine(id: 2, time: 3, text: "No, I can't sleep until I feel your touch")])
        let model = FakeModel("m", [.reply(#"{"lines":[{"id":1,"text":"言った 光に目がくらむ"},{"id":2,"text":"眠れない 君に触れるまで"}]}"#)])
        var results: [LyricsTranslationEngine.Translation] = []
        for try await result in LyricsTranslationEngine(best: [model]).translations(of: sheet, to: "ja", patience: .seconds(30)) {
            results.append(result)
        }
        #expect(results.map(\.lines) == [[1: "言った 光に目がくらむ", 2: "眠れない 君に触れるまで"]])
        #expect(results.first?.isBest == true)
        #expect(model.requests.count == 1)
    }

    @Test func keepsTheRestWhenRepairFails() async throws {
        let model = FakeModel("best", [.reply(json([1: "誰もいない夜道を歩く", 3: "いつも君を想っていた"])), .fail(.busy)])
        let results = try await run([model])
        #expect(results[0].lines.count == 2)
        #expect(!results[0].isBest)
    }

    @Test func fallsBackWhenTheBestModelFailsOrAnswersBadly() async throws {
        for step in [FakeModel.Step.fail(.quota), .reply("{}")] {
            let results = try await run([FakeModel("best", [step]), FakeModel("backup", [.reply(good)])])
            #expect(results.map(\.model) == ["backup"])
            #expect(!results[0].isBest)
        }
    }

    @Test func doesNotTryOtherModelsWithAWrongKey() async {
        let backup = FakeModel("backup", [.reply(good)])
        await #expect(throws: TranslationError.invalidKey) {
            try await run([FakeModel("best", [.fail(.invalidKey)]), backup])
        }
        #expect(backup.requests.isEmpty)
    }

    @Test func reportsTheMostUsefulReasonWhenAllFail() async {
        await #expect(throws: TranslationError.quota) {
            try await run([FakeModel("best", [.fail(.quota)]), FakeModel("backup", [.fail(.modelUnavailable)])])
        }
    }

    @Test func showsTheBackupFirstWhenTheBestModelIsSlow() async throws {
        let results = try await run([FakeModel("best", delay: .milliseconds(600), [.reply(good)]),
                                     FakeModel("backup", [.reply(good)])], patience: .milliseconds(50))
        #expect(results.map(\.model) == ["backup", "best"])
        #expect(results.map(\.isBest) == [false, true])
    }

    @Test func doesNotSpendTheBackupWhenTheBestModelIsQuick() async throws {
        let backup = FakeModel("backup", [.reply(good)])
        let results = try await run([FakeModel("best", [.reply(good)]), backup], patience: .seconds(5))
        #expect(results.map(\.model) == ["best"])
        #expect(backup.requests.isEmpty)
    }

    @Test func keepsTheBackupResultWhenTheBestModelFailsLater() async throws {
        let results = try await run([FakeModel("best", delay: .milliseconds(400), [.fail(.timedOut)]),
                                     FakeModel("backup", [.reply(good)])], patience: .milliseconds(20))
        #expect(results.map(\.model) == ["backup"])
    }

    @Test func triesEveryGoodModelBeforeTheBackups() async throws {
        let backup = FakeModel("backup", [.reply(good)])
        let engine = LyricsTranslationEngine(best: [FakeModel("a", [.fail(.quota)]), FakeModel("b", [.reply(good)])],
                                             backups: [backup])
        for try await result in engine.translations(of: sheet, to: "ja", patience: .seconds(30)) {
            #expect(result.model == "b" && result.isBest)
        }
        #expect(backup.requests.isEmpty)
    }

    @Test func stopsWhenCancelled() async throws {
        let task = Task { try await run([FakeModel("best", [.hang])]) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let results = (try? await task.value) ?? []
        #expect(results.isEmpty)
    }
}

struct TranslationPromptTests {
    @Test func describesStructureToTheModel() {
        let sheet = LyricSheet(title: "T", artist: "A", lyrics: [
            LyricLine(id: 1, time: 0, text: "one", endTime: 1), LyricLine(id: 2, time: 1, text: "two", endTime: 2,
                                                                          backgroundText: "(yeah)", side: .trailing),
            LyricLine(id: 3, time: 10, text: "three"),
        ])
        let input = TranslationPrompt.translate(sheet)
        #expect(input.contains("[1] A: one\n[2] B: two (+ yeah)\n\n[3] A: three"))
        #expect(input.contains("translate every line except"))
    }

    @Test func keepsTheRequestShort() {
        // 繰り返しの行は本文を送らない
        let words = ["la la love you", "hold me tight", "never let go"]
        let sheet = LyricSheet(title: "T", artist: "A", lyrics: (0..<12).map {
            LyricLine(id: $0, time: Double($0), text: words[$0 % 3]) })
        let input = TranslationPrompt.translate(sheet)
        #expect(input.contains("[4 = 1]"))
        #expect(input.components(separatedBy: "hold me tight").count - 1 == 1)
        // 決まりごとは短く（日本語の注意を含めて 3,000 文字まで）
        #expect(TranslationPrompt.instructions(for: "ja").count < 3_000)
        // 訳し直しでは、直す行の前後だけを見せる
        let long = LyricSheet(title: "T", artist: "A", lyrics: (0..<40).map {
            LyricLine(id: $0, time: Double($0) * 10, text: "line \($0)") })
        let repair = TranslationPrompt.repair(long, reading: "r", translations: [:], ids: [20])
        #expect(repair.contains("[18] line 18") && repair.contains("[22] line 22"))
        #expect(!repair.contains("[17]") && !repair.contains("[23]") && repair.contains("→ ???"))
    }

    @Test func cacheKeyDependsOnLanguageLyricsAndPrompt() {
        let sheet = LyricSheet(title: "T", artist: "A", lyrics: [LyricLine(id: 1, time: 0, text: "one")])
        let key = LyricsTranslationEngine.cacheKey(for: sheet, to: "ja")
        #expect(key != LyricsTranslationEngine.cacheKey(for: sheet, to: "ko"))
        #expect(key.hasPrefix(TranslationPrompt.fingerprint(for: "ja")))
    }

    @Test func everySelectableLanguageHasNotes() {
        #expect(TranslationSettings.languages.allSatisfy { TranslationPrompt.notes[$0] != nil })
    }
}

struct LyricsLanguageTests {
    @Test func skipsSongsInTheTargetLanguage() {
        #expect(!LyricsLanguage.needsTranslation(["夜空を見上げて", "Baby I love you so much"], to: "ja"))
        #expect(LyricsLanguage.needsTranslation(["I walk this empty street", "You were on my mind"], to: "ja"))
        #expect(!LyricsLanguage.needsTranslation(["♪", ""], to: "ja"))
    }

    @Test func comparesLanguagesAcrossRegions() {
        #expect(LyricsLanguage.isSameLanguage("en-US", "en"))
        #expect(LyricsLanguage.isSameLanguage("zh-CN", "zh-Hans"))
        #expect(!LyricsLanguage.isSameLanguage("zh-Hans", "zh-Hant"))
    }
}

struct GeminiModelTests {
    @Test func joinsStreamedChunksAndSkipsThoughts() throws {
        var answer = GeminiModel.Answer(model: "gemini-flash-latest")
        try answer.add(Data(#"{"candidates":[{"content":{"parts":[{"text":"hm","thought":true},{"text":"{\"a\""}]}}],"modelVersion":"gemini-3.8-flash"}"#.utf8))
        try answer.add(Data(#"{"candidates":[{"content":{"parts":[{"text":":1}"}]},"finishReason":"STOP"}]}"#.utf8))
        let reply = try answer.reply()
        #expect(reply.text == #"{"a":1}"#)
        #expect(reply.model == "gemini-3.8-flash")
    }

    @Test func reportsRefusals() throws {
        var blocked = GeminiModel.Answer(model: "m")
        #expect(throws: TranslationError.declined) {
            try blocked.add(Data(#"{"promptFeedback":{"blockReason":"PROHIBITED_CONTENT"}}"#.utf8))
        }
        var recited = GeminiModel.Answer(model: "m")
        try recited.add(Data(#"{"candidates":[{"finishReason":"RECITATION"}]}"#.utf8))
        #expect(throws: TranslationError.declined) { try recited.reply() }
    }

    @Test func reportsAnErrorThatArrivesMidway() throws {
        var answer = GeminiModel.Answer(model: "m")
        try answer.add(Data(#"{"candidates":[{"content":{"parts":[{"text":"{"}]}}]}"#.utf8))
        #expect(throws: TranslationError.busy) {
            try answer.add(Data(#"{"error":{"code":503,"message":"high demand"}}"#.utf8))
        }
    }

    @Test func mapsErrors() {
        #expect(GeminiModel.error(status: 400, message: "API_KEY_INVALID") == .invalidKey)
        #expect(GeminiModel.error(status: 403, message: "API key was reported as leaked") == .invalidKey)
        #expect(GeminiModel.error(status: 403, message: "") == .modelUnavailable)
        #expect(GeminiModel.error(status: 404, message: "") == .modelUnavailable)
        #expect(GeminiModel.error(status: 429, message: "") == .quota)
        #expect(GeminiModel.error(status: 503, message: "") == .busy)
    }

    @Test func picksTheNewestFlashModel() {
        #expect(GeminiModel.newestFlash(in: ["gemini-3.1-flash-lite", "gemini-3.8-flash", "gemini-3.5-flash-lite",
                                             "gemini-9-flash-image", "gemini-flash-latest", "gemini-4-neon"])
            == "gemini-3.5-flash-lite")
        #expect(GeminiModel.newestFlash(in: ["gemini-3.8-flash", "gemini-4-flash"]) == "gemini-4-flash")
        #expect(GeminiModel.newestFlash(in: []) == nil)
    }

    @Test func namesModelsForDisplay() {
        #expect(GeminiModel.displayName("gemini-3.8-flash-lite") == "Gemini 3.8 Flash-Lite")
        #expect(GeminiModel.displayName("gemini-4-hydrogen") == "Gemini 4 Hydrogen")
    }

    @Test func buildsAnOrderedSchema() {
        let schema = GeminiModel.schema(TranslationPrompt.translation)
        #expect(schema["propertyOrdering"] as? [String] == ["reading", "lines"])
    }
}

struct TranslationCacheTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func savesByKeyAndRemovesTheOldFormat() async throws {
        let old = folder.appendingPathComponent("Translations", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appendingPathComponent("old.json"))

        let cache = LyricsDiskCache(directory: folder)
        let translation = LyricsTranslationEngine.Translation(lines: [1: "a", 12: "b"], model: "m", isBest: true)
        await cache.saveTranslation("key", translation)
        #expect(await cache.loadTranslation("key") == translation)
        #expect(await cache.loadTranslation("other") == nil)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        // 「保存した歌詞」の曲数には数えない
        let usage = await cache.usage()
        #expect(usage.count == 0 && usage.bytes > 0)
        await cache.removeAll()
        #expect(await cache.loadTranslation("key") == nil)
    }
}

struct GeminiQuotaTests {
    private func fresh() -> GeminiQuota {
        let name = "quota-test-\(UUID().uuidString)"
        return GeminiQuota(defaults: UserDefaults(suiteName: name)!)
    }

    private let daily = #"""
    {"error": {"code": 429, "message": "Quota exceeded ... model: gemini-3.8-flash ... Please retry in 16h19m10.7s.",
     "details": [{"violations": [{"quotaId": "GenerateRequestsPerDayPerProjectPerModel-FreeTier",
       "quotaDimensions": {"model": "gemini-3.8-flash", "location": "global"}, "quotaValue": "20"}]},
      {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "58770s"}]}}
    """#

    @Test func remembersADailyLimitUntilItResets() {
        let quota = fresh()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let limit = quota.record(daily, for: "gemini-flash-latest", now: now)
        #expect(limit.isDaily)
        #expect(abs(limit.until.timeIntervalSince(now) - (16 * 3600 + 19 * 60 + 11.7)) < 1)
        // 別名でも、実際のモデル名でも避ける
        #expect(quota.blockedUntil("gemini-flash-latest", now: now) != nil)
        #expect(quota.blockedUntil("gemini-3.8-flash", now: now) != nil)
        #expect(quota.blockedUntil("gemini-3.6-flash", now: now) == nil)
        #expect(quota.blockedUntil("gemini-flash-latest", now: limit.until.addingTimeInterval(1)) == nil)
    }

    @Test func waitsOnlyBrieflyForAPerMinuteLimit() {
        let now = Date()
        let limit = GeminiQuota.limit(in: #""quotaId": "GenerateRequestsPerMinutePerProjectPerModel-FreeTier", "retryDelay": "12s""#,
                                      now: now)
        #expect(!limit.isDaily)
        #expect(abs(limit.until.timeIntervalSince(now) - 13) < 0.5)
        let unknown = GeminiQuota.limit(in: "", now: now)
        #expect(!unknown.isDaily && abs(unknown.until.timeIntervalSince(now) - 60) < 0.5)
    }

    @Test func resetsAtMidnightPacific() {
        // 2026-12-18 12:00 JST → 2026-12-18 17:00 JST（太平洋標準時の 0 時）
        let noon = ISO8601DateFormatter().date(from: "2026-12-18T03:00:00Z")!
        #expect(GeminiQuota.nextReset(after: noon) == ISO8601DateFormatter().date(from: "2026-12-18T08:00:00Z")!)
    }

    @Test func skipsAModelThatIsOutOfQuotaWithoutAsking() async throws {
        let quota = fresh()
        quota.record(daily, for: "gemini-flash-latest")
        let protocolClass = CountingURLProtocol.self
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        let model = GeminiModel(choice: .named("gemini-flash-latest"), thinking: .low, apiKey: "k",
                                session: URLSession(configuration: configuration), quota: quota)
        await #expect(throws: TranslationError.quota) {
            try await model.reply(to: ModelRequest(instructions: "", input: "", output: .string(""), maxOutputTokens: 10))
        }
        #expect(CountingURLProtocol.requests.withLock { $0 } == 0)
    }
}

/// 通信せずに数だけ数える
final class CountingURLProtocol: URLProtocol {
    static let requests = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
