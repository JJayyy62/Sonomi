import Foundation

/// 歌詞の翻訳エンジン。
///
/// 1. `LyricSheet`：歌詞を、段落・歌い手・バックコーラス・繰り返しの分かる形にし（感嘆詞だけの行は訳さない）
/// 2. `TranslationPrompt`：1 回の依頼で、曲全体の読み解きと各行の訳を書いてもらう
/// 3. `TranslationReview`：行ごとに確かめ、抜けや訳していない行があれば、その行だけもう一度頼む（1 回だけ）
/// 4. 行の番号（`LyricLine.id`）ごとの訳を返す
///
/// 良い訳を書くモデルほど遅く、混んでいると返事が来ないこともあるので、速いモデルを予備に使う
struct LyricsTranslationEngine: Sendable {
    /// 良い訳を書くモデル（順に試す）
    let best: [any LanguageModel]
    /// 速いモデル（順に試す）
    var backups: [any LanguageModel] = []

    struct Translation: Equatable, Sendable, Codable {
        /// 行の番号（`LyricLine.id`）→ 訳。訳さなくてよい行（掛け声など）は入っていない
        var lines: [Int: String]
        /// 実際に訳したモデル（例: "gemini-3.8-flash"）
        var model: String
        /// 良い訳を書くモデル（`best`）で、全部の行を訳せたか。そうでなければ、保存しても早めに訳し直す
        var isBest: Bool
    }

    private static let maxOutputTokens = 32_768

    /// 訳の組み立て方（感嘆詞の付け直しなど、頼み方以外）を変えたら上げる。以前の保存を使わないため
    private static let format = "4"

    /// 保存した訳の照合に使う指紋。頼み方・言語・歌詞のどれかが変われば変わる
    static func cacheKey(for sheet: LyricSheet, to language: String) -> String {
        [TranslationPrompt.fingerprint(for: language), format, language, sheet.fingerprint].joined(separator: "|")
    }

    /// 訳す。`best` のモデルの訳を待ち、どれも答えられなければ予備のモデルに頼む。
    ///
    /// `patience`：これだけ待っても訳が来なければ、予備のモデルにも並行して頼む。
    /// 予備の訳が先に来たらそれを先に返し、`best` の訳も待って、来たら続けて返す。
    /// そのため結果は 1 つか 2 つで、2 つ目のほうが良い訳
    func translations(of sheet: LyricSheet, to language: String,
                      patience: Duration) -> AsyncThrowingStream<Translation, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(sheet, to: language, patience: patience) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum Event: Sendable {
        case best(Result<Translation, any Error>)
        case backup(Result<Translation, any Error>)
        case patienceOver
    }

    private func run(_ sheet: LyricSheet, to language: String, patience: Duration,
                     yield: (Translation) -> Void) async throws {
        try await withThrowingTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            var bestPending = true, backupStarted = false, backupPending = false, delivered = false
            var failures: [TranslationError] = []
            func startBackup() {
                guard !backupStarted, !backups.isEmpty else { return }
                (backupStarted, backupPending) = (true, true)
                group.addTask { .backup(await result { try await translate(sheet, to: language, trying: backups) }) }
            }
            group.addTask { .best(await result { try await translate(sheet, to: language, trying: best) }) }
            group.addTask {
                try await Task.sleep(for: patience)
                return .patienceOver
            }
            while let event = try await group.next() {
                switch event {
                case .best(.success(let translation)):
                    yield(translation)
                    return
                case .backup(.success(var translation)):
                    translation.isBest = false
                    yield(translation)
                    delivered = true
                    backupPending = false
                case .best(.failure(let error)):
                    bestPending = false
                    guard let error = error as? TranslationError else { throw error }
                    if !delivered, !error.isWorthAnotherModel { throw error }
                    failures.append(error)
                    startBackup()
                case .backup(.failure(let error)):
                    backupPending = false
                    guard let error = error as? TranslationError else { throw error }
                    failures.append(error)
                case .patienceOver:
                    startBackup()
                }
                if !bestPending, !backupPending {
                    if delivered { return }
                    throw Self.summary(of: failures)
                }
            }
        }
    }

    private func result(_ work: () async throws -> Translation) async -> Result<Translation, any Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    /// モデルを順に試す
    private func translate(_ sheet: LyricSheet, to language: String,
                           trying models: [any LanguageModel]) async throws -> Translation {
        var failures: [TranslationError] = []
        for model in models {
            do {
                return try await translate(sheet, to: language, with: model)
            } catch let error as TranslationError {
                guard error.isWorthAnotherModel else { throw error }
                failures.append(error)
            }
        }
        throw Self.summary(of: failures)
    }

    private func translate(_ sheet: LyricSheet, to language: String,
                           with model: any LanguageModel) async throws -> Translation {
        let instructions = TranslationPrompt.instructions(for: language)
        let reply = try await model.reply(to: ModelRequest(
            instructions: instructions, input: TranslationPrompt.translate(sheet),
            output: TranslationPrompt.translation, maxOutputTokens: Self.maxOutputTokens))
        #if DEBUG
        print("[Translation] reading:", reply.text.prefix { $0 != "[" })
        #endif
        var draft = TranslationReview.read(reply.text)
        let issues = TranslationReview.issues(in: draft.lines, of: sheet, to: language)
        var problems = sheet.linesToTranslate.map(\.id).filter { issues[$0] != nil }
        // 半分以上使えないなら、直すより別のモデルに頼む（訳し残しなど、表示はできる行は数えない）
        guard problems.filter({ issues[$0]?.isUsable != true }).count * 2 <= sheet.linesToTranslate.count else {
            #if DEBUG
            print("[Translation] too many problems", problems.map { "\($0): \(issues[$0]!) \(draft.lines[$0] ?? "(missing)")" })
            #endif
            throw TranslationError.badResponse
        }

        if !problems.isEmpty {
            #if DEBUG
            print("[Translation] repairing", problems.map { "\($0): \(draft.lines[$0] ?? "(missing)")" })
            #endif
            let fixed = try await repair(problems, issues: issues, in: draft, of: sheet,
                                         instructions: instructions, with: model)
            for id in problems {
                // 一部を訳し残した訳は、訳し直せなくても、ほかの部分の意味は合っているので残す
                let usable = issues[id]?.isUsable == true ? draft.lines[id] : nil
                draft.lines[id] = fixed[id] ?? usable
            }
            problems = problems.filter { draft.lines[$0] == nil }
        }
        let lines = TranslationReview.displayable(sheet.fillingRepeats(draft.lines), of: sheet)
        return Translation(lines: lines, model: reply.model, isBest: problems.isEmpty)
    }

    /// 問題のあった行だけを訳し直す。失敗しても、ほかの行の訳は使えるので続ける
    private func repair(_ ids: [Int], issues: [Int: TranslationReview.Issue], in draft: TranslationReview.Draft,
                        of sheet: LyricSheet, instructions: String,
                        with model: any LanguageModel) async throws -> [Int: String] {
        let kept = draft.lines.filter { !ids.contains($0.key) }
        do {
            let reply = try await model.reply(to: ModelRequest(
                instructions: instructions,
                input: TranslationPrompt.repair(sheet, reading: draft.reading, translations: kept, ids: ids,
                                                hints: issues.compactMapValues {
                                                    if case .keptForeign(let part) = $0 { part } else { nil }
                                                }),
                output: TranslationPrompt.repaired, maxOutputTokens: Self.maxOutputTokens))
            return TranslationReview.read(reply.text).lines
        } catch let error as TranslationError {
            #if DEBUG
            print("[Translation] repair failed:", error)
            #endif
            return [:]
        }
    }

    /// どのモデルも答えられなかったとき、利用者に伝える理由（早く直るものを優先する）
    static func summary(of failures: [TranslationError]) -> TranslationError {
        let order: [TranslationError] = [.busy, .timedOut, .rateLimited, .quota, .declined, .badResponse]
        return order.first(where: failures.contains) ?? failures.last ?? .modelUnavailable
    }
}
