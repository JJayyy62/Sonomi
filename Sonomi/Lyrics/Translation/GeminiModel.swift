import Foundation

/// Google の Gemini API（streamGenerateContent）
struct GeminiModel: LanguageModel {
    /// どのモデルを使うか
    enum Choice: Sendable, Equatable {
        /// 名前を決めたモデル。新しいモデルに自動で追従する別名（"-latest"）も使える
        case named(String)
        /// このキーで使える Flash-Lite（無ければ Flash）のうち一番新しいもの（決めておいたモデルが廃止されたときのため）
        case newestAvailable
    }

    /// 答える前にどれだけ考えさせるか
    enum Thinking: String, Sendable { case minimal, low, medium, high }

    let choice: Choice
    let thinking: Thinking
    let apiKey: String
    /// 何も届かないまま待つ長さ（秒）
    var timeout: TimeInterval = 60
    /// 混雑（503 など）のとき、待ってから試し直す間隔（秒）
    var retryDelays: [Double] = [1.5, 4]
    var session: URLSession = .shared
    /// 上限に達したモデルを覚えておく場所
    var quota: GeminiQuota = .shared
    /// 1 分あたりの上限に当たったとき、これ以内に回復するなら待って試し直す（秒）
    var rateLimitWait: TimeInterval = 20

    /// 良い訳を書くモデル。無料枠でも使えるが、1 日 20 回ずつと少ない。回数も混み具合もモデルごとなので、並べておくと長く使える。
    /// 実測（2026-12-18、無料枠）では、空いていれば 1 曲 13〜30 秒、混んでいると 1 分以上何も返らないこともある
    static func best(apiKey: String) -> [GeminiModel] {
        ["gemini-4-hydrogen", "gemini-flash-latest", "gemini-3.6-flash"].map {
            GeminiModel(choice: .named($0), thinking: .low, apiKey: apiKey, timeout: 75, retryDelays: [2])
        }
    }

    /// 速くて無料枠の回数も多いモデル（1 曲 5〜15 秒）。口調の一貫性や慣用句の訳は `best` に劣る
    static func fast(apiKey: String) -> [GeminiModel] {
        [
            // 混雑はすぐに分かり、少し待てば通ることが多いので、ねばって試し直す
            GeminiModel(choice: .named("gemini-flash-lite-latest"), thinking: .low, apiKey: apiKey,
                        retryDelays: [1.5, 3, 6]),
            GeminiModel(choice: .named("gemini-3.1-flash-lite"), thinking: .low, apiKey: apiKey),
            GeminiModel(choice: .newestAvailable, thinking: .low, apiKey: apiKey),
        ]
    }

    private static let base = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!

    func reply(to request: ModelRequest) async throws -> ModelReply {
        let name: String
        switch choice {
        case .named(let fixed): name = fixed
        case .newestAvailable: name = try await newestModel()
        }
        var thinking: Thinking? = thinking
        var delays = retryDelays[...]
        var waitedForRate = false
        while true {
            // 上限に達したモデルには、回復するまで頼まない（頼んでも断られるだけ）
            if let until = quota.blockedUntil(name) {
                let wait = until.timeIntervalSinceNow
                guard !waitedForRate, wait <= rateLimitWait else {
                    throw wait <= 5 * 60 ? TranslationError.rateLimited : TranslationError.quota
                }
                waitedForRate = true
                try await Task.sleep(for: .seconds(max(wait, 0)))
            }
            do {
                let reply = try await generate(request, model: name, thinking: thinking)
                quota.learn(alias: name, model: reply.model)
                return reply
            } catch GeminiError.thinkingUnsupported where thinking != nil {
                thinking = nil // この深さを受け付けないモデル：モデルの既定にまかせる
            } catch GeminiError.overLimit(let message) {
                // 1 分あたりの上限なら、上で待って 1 回だけ試し直す。1 日の上限なら、次のモデルへ
                let limit = quota.record(message, for: name)
                if limit.isDaily { throw TranslationError.quota }
            } catch TranslationError.busy where !delays.isEmpty {
                try await Task.sleep(for: .seconds(delays.removeFirst()))
            }
        }
    }

    private enum GeminiError: Error {
        case thinkingUnsupported
        /// 429。返事の本文（上限の種類と、回復までの時間が入っている）
        case overLimit(String)
    }

    private func generate(_ request: ModelRequest, model: String, thinking: Thinking?) async throws -> ModelReply {
        // temperature は既定のまま（Gemini 3 以降は既定より下げると、同じ文を繰り返して終わらなくなることがある）
        var config: [String: Any] = [
            "maxOutputTokens": request.maxOutputTokens,
            "responseMimeType": "application/json",
            "responseSchema": Self.schema(request.output),
        ]
        if let thinking { config["thinkingConfig"] = ["thinkingLevel": thinking.rawValue] }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": request.instructions]]],
            "contents": [["role": "user", "parts": [["text": request.input]]]],
            "generationConfig": config,
        ]
        // 書けた分から順に受け取る。まとめて受け取ると、混んでいて書くのが遅いだけの返事まで待ちきれずに捨ててしまう
        // （timeoutInterval は、何も届かないまま待つ長さになる）
        var call = URLRequest(url: Self.base.appending(path: "models/\(model):streamGenerateContent")
            .appending(queryItems: [URLQueryItem(name: "alt", value: "sse")]))
        call.httpMethod = "POST"
        call.timeoutInterval = timeout
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: body)
        #if DEBUG
        let started = Date()
        func log(_ text: String) {
            print("[Gemini] \(model) thinking=\(thinking?.rawValue ?? "default")",
                  String(format: "%.1fs", Date().timeIntervalSince(started)), text)
        }
        #endif
        call.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        do {
            let (bytes, response) = try await session.bytes(for: call)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var message = ""
                for try await line in bytes.lines { message += line + "\n" }
                #if DEBUG
                log("→ \(status) \(message.prefix(1500))")
                #endif
                if status == 400, thinking != nil, message.lowercased().contains("thinking") {
                    throw GeminiError.thinkingUnsupported
                }
                if status == 429 { throw GeminiError.overLimit(message) }
                throw Self.error(status: status, message: message)
            }
            var answer = Answer(model: model)
            for try await line in bytes.lines where line.hasPrefix("data:") {
                #if DEBUG
                if answer.text.isEmpty { log("first data") }
                #endif
                #if DEBUG
                if line.contains("\"error\"") { log(String(line.prefix(400))) }
                #endif
                do {
                    try answer.add(Data(line.dropFirst(5).utf8))
                } catch TranslationError.quota {
                    throw GeminiError.overLimit(String(line))
                }
            }
            #if DEBUG
            log("→ 200 \(answer.model) \(answer.usage) \(answer.finishReason ?? "cut off")")
            #endif
            return try answer.reply()
        } catch let error as URLError {
            #if DEBUG
            log("→ \(error.code)")
            #endif
            throw Self.error(error)
        }
    }

    private static func error(_ error: URLError) -> any Error {
        switch error.code {
        case .cancelled: CancellationError()
        case .timedOut: TranslationError.timedOut
        default: TranslationError.offline
        }
    }

    static func error(status: Int, message: String) -> TranslationError {
        switch status {
        case 400 where message.contains("API_KEY_INVALID"), 401: .invalidKey
        case 403 where message.localizedCaseInsensitiveContains("api key"): .invalidKey
        // キーは正しいが、このモデルを使えない
        case 403, 404: .modelUnavailable
        case 429: .quota
        case 500, 502, 503, 504: .busy
        default: .server(status)
        }
    }

    // MARK: 返事

    /// 少しずつ届く返事をつなげたもの
    struct Answer {
        private(set) var text = ""
        private(set) var model: String
        private(set) var usage = ""
        private(set) var finishReason: String?

        /// `model`：頼んだモデル。返事に実際のモデル名（別名で頼んだときも入っている）があれば、そちらにする
        init(model: String) { self.model = model }

        private struct Chunk: Decodable {
            struct Candidate: Decodable {
                let content: Content?
                let finishReason: String?
            }
            struct Content: Decodable { let parts: [Part]? }
            struct Part: Decodable { let text: String?; let thought: Bool? }
            struct Feedback: Decodable { let blockReason: String? }
            struct Usage: Decodable {
                let promptTokenCount: Int?, candidatesTokenCount: Int?, thoughtsTokenCount: Int?
            }
            struct Failure: Decodable { let code: Int?; let message: String? }
            /// 混雑などで、返事の途中でエラーに変わることがある
            let error: Failure?
            let candidates: [Candidate]?
            let promptFeedback: Feedback?
            let usageMetadata: Usage?
            let modelVersion: String?
        }

        mutating func add(_ data: Data) throws {
            guard let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { throw TranslationError.badResponse }
            if let failure = chunk.error {
                throw GeminiModel.error(status: failure.code ?? 503, message: failure.message ?? "")
            }
            if chunk.promptFeedback?.blockReason != nil { throw TranslationError.declined }
            let candidate = chunk.candidates?.first
            text += candidate?.content?.parts?.filter { $0.thought != true }.compactMap(\.text).joined() ?? ""
            finishReason = candidate?.finishReason ?? finishReason
            model = chunk.modelVersion ?? model
            if let used = chunk.usageMetadata {
                usage = "in=\(used.promptTokenCount ?? 0) out=\(used.candidatesTokenCount ?? 0) think=\(used.thoughtsTokenCount ?? 0)"
            }
        }

        func reply() throws -> ModelReply {
            switch finishReason {
            case "SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII": throw TranslationError.declined
            default: break
            }
            guard !text.isEmpty else { throw TranslationError.badResponse }
            return ModelReply(text: text, model: model)
        }
    }

    /// `OutputShape` を Gemini の responseSchema にする
    static func schema(_ shape: ModelRequest.OutputShape) -> [String: Any] {
        switch shape {
        case .string(let about): return ["type": "STRING", "description": about]
        case .integer(let about): return ["type": "INTEGER", "description": about]
        case .array(let item, let about): return ["type": "ARRAY", "items": schema(item), "description": about]
        case .object(let fields, let about):
            return ["type": "OBJECT", "description": about,
                    "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0.name, schema($0.shape)) }),
                    "required": fields.map(\.name), "propertyOrdering": fields.map(\.name)]
        }
    }

    // MARK: 使えるモデルを調べる

    private func newestModel() async throws -> String {
        var call = URLRequest(url: Self.base.appending(path: "models")
            .appending(queryItems: [URLQueryItem(name: "pageSize", value: "200")]))
        call.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: call)
        } catch let error as URLError {
            throw Self.error(error)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Self.error(status: status, message: String(decoding: data, as: UTF8.self))
        }
        struct List: Decodable {
            struct Model: Decodable { let name: String; let supportedGenerationMethods: [String]? }
            let models: [Model]?
        }
        let names = ((try? JSONDecoder().decode(List.self, from: data))?.models ?? [])
            .filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
            .map { $0.name.replacingOccurrences(of: "models/", with: "") }
        #if DEBUG
        print("[Gemini] models:", names.joined(separator: ", "))
        #endif
        guard let newest = Self.newestFlash(in: names) else { throw TranslationError.modelUnavailable }
        return newest
    }

    /// "gemini-3.8-flash-lite" のように版の番号が付いたもののうち、番号が一番大きい Flash-Lite。無ければ Flash
    /// （"-latest" などの別名や、preview・image などの派生版は除く）
    static func newestFlash(in names: [String]) -> String? {
        let versions = names.compactMap { name -> (name: String, rank: [Int])? in
            guard let match = name.wholeMatch(of: /gemini-(\d+)(?:\.(\d+))?-flash(-lite)?/) else { return nil }
            return (name, [match.3 == nil ? 0 : 1, Int(match.1) ?? 0, match.2.flatMap { Int($0) } ?? 0])
        }
        return versions.max { $0.rank.lexicographicallyPrecedes($1.rank) }?.name
    }

    /// 表示用のモデル名（"gemini-3.8-flash-lite" → "Gemini 3.8 Flash-Lite"）
    static func displayName(_ model: String) -> String {
        model.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
            .replacingOccurrences(of: "Flash Lite", with: "Flash-Lite")
    }
}
