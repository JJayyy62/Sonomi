import Foundation
import NaturalLanguage

/// 歌詞の翻訳（Google の Gemini API）。
///
/// - 1 曲分の歌詞をまとめて 1 回で送り、行ごとの訳を同じ順番の配列で受け取る（曲全体の文脈を踏まえて訳せる）
/// - 翻訳先の言語にもともと書かれている行は訳さない（日本語と英語が混ざった曲など）
/// - API キーは利用者が Google AI Studio で取得し、設定画面で入力する（キーチェーンに保存）
enum LyricsTranslator {
    static let enabledKey = "lyricsTranslationEnabled"
    /// 翻訳先の言語。空なら端末の設定言語
    static let languageKey = "lyricsTranslationLanguage"
    private static let apiKeyName = "gemini.apiKey"

    /// 使うモデル。新しいモデルに自動で追従する別名を使う。
    /// - Flash-Lite を先に使う：速く（1 曲数秒）、無料枠の回数も多い。歌詞の翻訳には十分な品質
    ///   （Flash は無料枠が 1 日 20 回ほどしかなく、考える処理が重くて 1 分以上かかることもある）
    /// - 使えなければ Flash を使う
    /// - どちらも廃止されていたら、API で使えるモデルの一覧を取って選ぶ
    /// Flash-Lite を先に使い、使えないときは Flash を使う。
    /// Flash を先にすると質は上がる見込みだが、考える処理を最小にできず（"minimal" は受け付けない）、
    /// 1 曲分の下訳と仕上げに 60 秒以上かかって間に合わなかったため
    private static let models = ["gemini-flash-lite-latest", "gemini-flash-latest"]
    private static let discoveredModelKey = "geminiDiscoveredModel"

    // MARK: 設定

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var apiKey: String? {
        get { Keychain.read(apiKeyName).flatMap { $0.isEmpty ? nil : $0 } }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { Keychain.delete(apiKeyName) } else { Keychain.save(trimmed, for: apiKeyName) }
        }
    }

    /// 選べる翻訳先の言語（BCP 47）
    static let languages = ["ja", "en", "ko", "zh-Hans", "zh-Hant", "es", "fr", "de", "it", "pt", "ru",
                            "th", "vi", "id"]

    /// 端末の設定言語（選べる言語のどれか。なければ英語）
    static var deviceLanguage: String {
        let preferred = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
        let code = preferred.languageCode?.identifier ?? "en"
        if code == "zh" {
            return preferred.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        }
        return languages.contains(code) ? code : "en"
    }

    /// いま使う翻訳先の言語
    static var targetLanguage: String {
        let chosen = UserDefaults.standard.string(forKey: languageKey) ?? ""
        return languages.contains(chosen) ? chosen : deviceLanguage
    }

    /// 同じ言語か（"en-US" と "en"、"zh-CN" と "zh-Hans" は同じ。"zh-Hans" と "zh-Hant" は違う）
    static func isSameLanguage(_ a: String, _ b: String) -> Bool {
        let first = Locale.Language(identifier: a).maximalIdentifier
        let second = Locale.Language(identifier: b).maximalIdentifier
        let (x, y) = (Locale.Language(identifier: first), Locale.Language(identifier: second))
        guard let code = x.languageCode, code == y.languageCode else { return false }
        return x.script == nil || y.script == nil || x.script == y.script
    }

    /// 言語の表示名（端末の言語で）
    static func displayName(_ language: String) -> String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    // MARK: 翻訳

    enum TranslationError: LocalizedError {
        case invalidKey
        case quota
        case busy
        case timedOut
        case thinkingUnsupported
        case noModel
        case badResponse
        case network(Int)

        var errorDescription: String? {
            switch self {
            case .invalidKey: return "Gemini の API キーが正しくありません"
            case .quota: return "Gemini の利用回数の上限に達しました。しばらくしてからお試しください"
            case .timedOut: return "Gemini の返事が遅すぎました。次に歌詞を開いたときにもう一度試します"
            case .thinkingUnsupported: return "翻訳できませんでした"
            case .busy: return "Gemini が混み合っています。次に歌詞を開いたときにもう一度試します"
            case .noModel: return "使える Gemini のモデルが見つかりませんでした。API キーを確認してください"
            case .badResponse: return "翻訳を読み取れませんでした"
            case .network(let status): return status == 0 ? "通信できませんでした" : "Gemini からエラーが返りました（\(status)）"
            }
        }
    }

    /// 訳す必要があるか。翻訳先の言語の行が 2 割以上あれば訳さない
    ///
    /// 歌詞全体の主な言語だけで決めると、英語の混ざった日本語の曲が「英語」と判定されて訳されてしまう。
    /// そのため 1 行ずつ言語を見て、翻訳先の言語で書かれた行の割合で決める。
    /// 日本語はかな（ひらがな・カタカナ）を含む行を日本語とみなす（短い行でも確実に判定できる）
    static func needsTranslation(_ texts: [String], to language: String) -> Bool {
        let lines = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in line.unicodeScalars.contains { CharacterSet.letters.contains($0) } }
        guard !lines.isEmpty else { return false }
        let inTarget = lines.filter { isWritten($0, in: language) }.count
        return Double(inTarget) / Double(lines.count) < targetShareToSkip
    }

    /// 翻訳先の言語の行がこの割合以上あれば、その言語の曲とみなして訳さない
    private static let targetShareToSkip = 0.2

    private static func isWritten(_ line: String, in language: String) -> Bool {
        if sameLanguage(language, "ja"), line.unicodeScalars.contains(where: isKana) { return true }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(line)
        guard let dominant = recognizer.dominantLanguage else { return false }
        return sameLanguage(dominant.rawValue, language)
    }

    private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3041...0x309F, 0x30A1...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: true
        default: false
        }
    }

    private static func sameLanguage(_ a: String, _ b: String) -> Bool {
        // NaturalLanguage は中国語を "zh-Hans" / "zh-Hant" で返す。ほかは言語コードで比べる
        if a.hasPrefix("zh") || b.hasPrefix("zh") { return a == b }
        return a.split(separator: "-").first == b.split(separator: "-").first
    }

    /// 訳した結果
    struct Translation: Sendable {
        /// `texts` と同じ長さ。訳さない行（翻訳先の言語で書かれている行など）は空文字
        var lines: [String]
        /// 実際に訳したモデル（例: "gemini-3.8-flash-lite"）。別名（"-latest"）で頼んでも、返事に入っている実際の名前
        var model: String
    }

    /// 表示用のモデル名（"gemini-3.8-flash-lite" → "Gemini 3.8 Flash-Lite"）
    static func displayName(model: String) -> String {
        model.split(separator: "-").map { part in
            switch part.lowercased() {
            case "gemini": return "Gemini"
            case "flash": return "Flash"
            case "lite": return "Lite"
            case "pro": return "Pro"
            case "latest": return "Latest"
            default: return String(part)
            }
        }
        .joined(separator: " ")
        .replacingOccurrences(of: "Flash Lite", with: "Flash-Lite")
    }

    /// 歌詞の各行を訳す
    /// 翻訳の頼み方
    enum PromptStyle: String, Sendable {
        /// 曲全体を文脈に、意味・雰囲気・言葉遊びが伝わるように訳す
        case standard
        /// Apple Music の歌詞の訳のような、話し言葉として自然な訳（直訳より自然さを優先し、意味は足さない）
        case natural
        /// 下訳（.standard の訳）を、言語の専門家のように原文と照らして直し、感情・ニュアンス・表現を整える
        case review
        /// 下訳と仕上げを 1 回の問い合わせでまとめて行う（各行について下訳 → 仕上げの訳を順に書いてもらう）
        case draftAndEdit
    }

    /// 頼み方と曲の情報（深い関数まで引数で渡さずに済むよう、この翻訳の処理の間だけ有効な値として持つ）
    struct PromptOptions: Sendable {
        /// 既定は Apple Music の訳のような自然な訳。.standard は比べるために残している
        var style: PromptStyle = .natural
        /// 曲名とアーティスト名。ふだんは渡さない：歌詞と曲名が食い違うと、Gemini が送った歌詞を訳さずに
        /// その曲の原詞を覚えている範囲で書き出すことがあった
        var song: String?
        /// Apple Music と同じ流れで訳すか：② 機械翻訳で下訳を作り → ③ 専門家の目で直して整える。
        /// 下訳と仕上げを 1 回の問い合わせでまとめて頼む。false なら style の頼み方で訳す
        var pipeline = true
        /// pipeline のとき、下訳と仕上げを別々の問い合わせ（2 回）にする（比べるため）
        var twoRequests = false
        /// 行をまたぐ文を、続けて読んだときに自然な語順になるよう訳す。
        /// 試したところ Flash-Lite では意味がずれる行が出たので、既定ではオフ
        var lineFlow = false
        /// 使うモデルを指定する（比べるため）
        var models: [String]?
        /// .review のときの下訳
        var draft: [String]?
    }
    @TaskLocal static var promptOptions = PromptOptions()

    /// 下訳（②）と仕上げ（③）を 1 回で頼む。各行について、先に下訳を書かせてから仕上げを書かせることで、
    /// 2 回に分けて頼んだときと同じように「原文と照らして直す」手順を踏ませる
    private static func draftAndEditPrompt(_ texts: [String], language: String, languageName: String) -> String {
        let numbered = texts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        You are a professional lyric translator and native \(languageName) editor translating a song into \(languageName) (\(language)) for a music app. Work in two steps for every line:
        1. "draft": a faithful translation that keeps the full meaning of the original line. Translate idioms by what they mean in context.
        2. "final": the edited translation. Compare the draft with the original, fix anything mistranslated, lost or added, then polish it into natural, everyday \(languageName) that a native speaker would actually say, carrying the emotion, nuance and cultural feel of the original. Let feelings come through in sentence endings and word choice rather than literal wording, and simplify wording when that reads more naturally. Never change the meaning.
        Rules for "final":
        - Keep everything the draft says, including asides addressed to the listener such as "you know" or "baby". Change the wording, never the content.
        - Read the whole song as one piece: keep the narrator's voice, pronouns and tone consistent, and translate repeated lines the same way.
        - Keep images and metaphors as images. Do not explain them, and do not add ideas that are not in the original.
        - Keep lines short and easy to read while the song plays. Leave out filler words that only exist for the melody.\(promptOptions.lineFlow ? lineFlowRule(languageName) : "")
        - Only use quotation marks where the original line has them.
        - Use an empty string for a line that is only sounds or vocalizations, or is already written in \(languageName).
        Return a JSON array of exactly \(texts.count) objects, one per line in the same order, each with "draft" and "final". No line numbers, notes or romanization.

        \(numbered)
        """
    }

    /// 歌詞は 1 つの文が何行かに分かれていることが多い。1 行ずつ訳すと日本語の語順では不自然になるので、
    /// 続けて読んだときに自然な 1 文になるよう、行の間で言葉を入れ替えてよいことにする（行の数と順番は変えない）
    private static func lineFlowRule(_ languageName: String) -> String {
        """

        - Lyrics often split one sentence across several lines. When a sentence continues onto the next line, translate those lines together so that, read in order, they form one natural \(languageName) sentence. You may move words between those lines to fit \(languageName) word order, but keep one translation per line, in the same order, and do not merge or drop lines.
        """
    }

    /// ③ 言語の専門家による調整の頼み方。原文と下訳を 1 行ずつ並べて渡す
    private static func reviewPrompt(_ texts: [String], draft: [String], language: String,
                                     languageName: String) -> String {
        let pairs = texts.enumerated().map { index, text in
            "\(index + 1). Original: \(text)\n   Draft: \(index < draft.count ? draft[index] : "")"
        }.joined(separator: "\n")
        return """
        You are a professional lyric translator and native \(languageName) editor finishing the \(languageName) (\(language)) translation of a song for a music app.
        Each line below shows the original lyric and a machine-translated draft. Edit the draft into the final translation:
        - First check each draft against its original. Fix mistranslations, and restore meaning that was lost or remove meaning that was added. Translate idioms by what they mean in context.
        - Then polish it into natural, everyday \(languageName) that a native speaker would actually say, carrying the emotion, nuance and cultural feel of the original. Let feelings come through in sentence endings and word choice rather than literal wording, and simplify wording when that reads more naturally.
        - Read the whole song as one piece: keep the narrator's voice, pronouns and tone consistent, and keep repeated lines translated the same way.
        - Keep images and metaphors as images. Do not explain them, and do not add ideas that are not in the original.
        - Keep lines short and easy to read while the song plays. Leave out filler words that only exist for the melody.
        - Only use quotation marks where the original line has them.
        - Return an empty string for a line that is only sounds or vocalizations, or is already written in \(languageName).
        - Return a JSON array of exactly \(texts.count) strings, one per line, in the same order, with no line numbers, notes or romanization.

        \(pairs)
        """
    }


    static func translate(_ texts: [String], to language: String, apiKey: String,
                          options: PromptOptions) async throws -> Translation {
        try await $promptOptions.withValue(options) {
            try await translate(texts, to: language, apiKey: apiKey)
        }
    }

    /// 歌詞を訳す。Apple Music の歌詞の訳と同じ流れにする：
    /// ① 原文の歌詞（取得済み）→ ② 機械翻訳で原文に忠実な下訳を作る → ③ 言語の専門家のように、原文と照らして
    /// 誤訳を直し、感情・文化的なニュアンス・表現を整える → ④ 原文と対応付けて保存・表示（LyricsStore）。
    /// ③ に失敗したときは ② の下訳を使う
    static func translate(_ texts: [String], to language: String, apiKey: String) async throws -> Translation {
        let options = promptOptions
        guard options.pipeline else { return try await translateOnce(texts, to: language, apiKey: apiKey) }
        guard options.twoRequests else {
            // 下訳と仕上げを 1 回の問い合わせで行う：各行について、まず原文に忠実な下訳を書き、
            // それを専門家の目で直した仕上げの訳を続けて書いてもらう（仕上げだけを表示に使う）
            var oneShot = options
            oneShot.style = .draftAndEdit
            oneShot.pipeline = false
            return try await $promptOptions.withValue(oneShot) {
                try await translateOnce(texts, to: language, apiKey: apiKey)
            }
        }

        var draftOptions = options
        draftOptions.style = .standard
        draftOptions.pipeline = false
        let draft = try await $promptOptions.withValue(draftOptions) {
            try await translateOnce(texts, to: language, apiKey: apiKey)
        }

        var reviewOptions = options
        reviewOptions.style = .review
        reviewOptions.pipeline = false
        reviewOptions.draft = draft.lines
        do {
            return try await $promptOptions.withValue(reviewOptions) {
                try await translateOnce(texts, to: language, apiKey: apiKey)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return draft
        }
    }

    /// 1 回訳す（使えるモデルを順に試す）
    private static func translateOnce(_ texts: [String], to language: String, apiKey: String) async throws -> Translation {
        var candidates = promptOptions.models ?? models
        if promptOptions.models == nil, let discovered = UserDefaults.standard.string(forKey: discoveredModelKey) {
            if !candidates.contains(discovered) { candidates.append(discovered) }
        }
        #if DEBUG
        // 開発用：起動引数 -SonomiGeminiModel <モデル名> で使うモデルを指定する
        if let forced = UserDefaults.standard.string(forKey: "SonomiGeminiModel") { candidates = [forced] }
        #endif
        var busy = false
        var retired = false
        var overQuota = false
        for model in candidates {
            do {
                return try await translateRetrying(texts, to: language, apiKey: apiKey, model: model)
            } catch TranslationError.network(404) {
                retired = true
                continue // このモデルは使えない（廃止など）：次のモデルで試す
            } catch TranslationError.busy, TranslationError.timedOut {
                busy = true
                continue // 混んでいる・返事が遅すぎる：次のモデルで試す
            } catch TranslationError.quota {
                overQuota = true
                continue // 無料枠の回数はモデルごと：次のモデルで試す
            }
        }
        // 決めておいたモデルが廃止されていた（あるいはどれも使えない）：このキーで使えるモデルを調べ直す
        if retired || overQuota || !busy, let model = try await discoverModel(apiKey: apiKey), !candidates.contains(model) {
            UserDefaults.standard.set(model, forKey: discoveredModelKey)
            do {
                return try await translateRetrying(texts, to: language, apiKey: apiKey, model: model)
            } catch TranslationError.busy, TranslationError.timedOut {
                busy = true
            } catch TranslationError.quota {
                overQuota = true
            }
        }
        if overQuota { throw TranslationError.quota }
        throw busy ? TranslationError.busy : TranslationError.noModel
    }

    /// このキーで使えるモデルのうち、文章を生成できる Flash 系（軽くて速い）で、名前が一番新しいもの
    private static func discoverModel(apiKey: String) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            throw TranslationError.network(0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 || status == 403 { throw TranslationError.invalidKey }
        guard status == 200 else { throw TranslationError.network(status) }
        struct List: Decodable {
            struct Model: Decodable { let name: String; let supportedGenerationMethods: [String]? }
            let models: [Model]?
        }
        #if DEBUG
        print("[Gemini] models (\(status)): " + ((try? JSONDecoder().decode(List.self, from: data))?.models ?? [])
            .filter { $0.name.contains("flash") }.map { "\($0.name)\($0.supportedGenerationMethods ?? [])" }
            .joined(separator: ", "))
        #endif
        // "gemini-3.8-flash-lite" のように版の番号が付いた Flash-Lite / Flash を選び、番号が一番大きいものを使う
        // （"-latest" などの別名や、preview・image などの派生版は除く）
        let versions: [(name: String, version: [Int])] = ((try? JSONDecoder().decode(List.self, from: data))?.models ?? [])
            .filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
            .compactMap { model in
                let name = model.name.replacingOccurrences(of: "models/", with: "")
                guard let match = name.wholeMatch(of: /gemini-(\d+(?:\.\d+)*)-flash(-lite)?/) else { return nil }
                // Flash-Lite を Flash より優先する（版の番号の後ろに 1 を付けて比べる）
                return (name, match.1.split(separator: ".").compactMap { Int($0) } + [match.2 == nil ? 0 : 1])
            }
        return versions.max { $0.version.lexicographicallyPrecedes($1.version) }?.name
    }

    /// Gemini は混雑時に 503 などを返すことがあるので、少し待って 2 回まで試し直す
    private static func translateRetrying(_ texts: [String], to language: String, apiKey: String,
                                          model: String) async throws -> Translation {
        for delay in [1.5, 4.0] {
            do {
                return try await translate(texts, to: language, apiKey: apiKey, model: model)
            } catch TranslationError.busy {
                try await Task.sleep(for: .seconds(delay))
            }
        }
        return try await translate(texts, to: language, apiKey: apiKey, model: model)
    }

    private static func translate(_ texts: [String], to language: String, apiKey: String,
                                  model: String) async throws -> Translation {
        // モデルが受け付ける一番軽い思考の設定を、軽い順に試す
        let settings: [[String: Any]?] = model.hasPrefix("gemini-2")
            ? [["thinkingBudget": 0], nil]
            : [["thinkingLevel": "minimal"], ["thinkingLevel": "low"], nil]
        // 前に受け付けられた設定から試す（受け付けない設定で回数を無駄にしないため）
        let rememberedKey = "geminiThinking.\(model)"
        let start = min(UserDefaults.standard.integer(forKey: rememberedKey), settings.count - 1)
        for index in start..<settings.count {
            do {
                let result = try await translate(texts, to: language, apiKey: apiKey, model: model,
                                                 thinking: settings[index])
                UserDefaults.standard.set(index, forKey: rememberedKey)
                return result
            } catch TranslationError.thinkingUnsupported where index < settings.count - 1 {
                continue
            }
        }
        throw TranslationError.badResponse
    }

    /// `thinking`：モデルの「考える」処理（思考）を軽くする設定。訳すだけなので深く考える必要はなく、
    /// 既定のまま考えさせると 1 曲で 1 分以上かかってタイムアウトすることがある
    private static func translate(_ texts: [String], to language: String, apiKey: String,
                                  model: String, thinking: [String: Any]?) async throws -> Translation {
        let languageName = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        let numbered = texts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let options = promptOptions
        let guidance: String
        switch options.style {
        case .standard:
            guidance = """
            - Translate line by line, using the whole song as context so the meaning, tone and wordplay come through naturally.
            """
        case .natural:
            guidance = """
            - Write it the way a professional lyric translator would for a music app: natural, everyday \(languageName) that a native speaker would actually say, not a word-for-word translation.
            - Use the whole song as context, and keep the narrator's voice, pronouns and tone consistent from line to line.
            - Prefer the natural phrasing over the literal one. It is fine to simplify wording (e.g. "the palm of your hand" can just be "your hand") or to use the passive or another construction if that sounds more natural.
            - Let the emotion come through in the sentence endings and word choice, the way spoken \(languageName) does.
            - Natural wording must not change the meaning. Translate idioms by what they mean in context (e.g. "leave it at that" means to stop there and say no more), and never turn a line into a different statement.
            - Keep the meaning of each line. Do not add ideas, explanations or images that are not in the original, and do not drop meaning.
            - Keep punctuation faithful to each line: only use quotation marks where the original line has them.
            - Keep lines short and easy to read while the song plays. Leave out filler words that only exist for the melody.
            """
        case .review, .draftAndEdit:
            guidance = ""
        }
        let songLine = options.song.map { "Song: \($0)\n" } ?? ""
        let prompt = options.style == .draftAndEdit ? draftAndEditPrompt(texts, language: language,
                                                                         languageName: languageName)
            : options.style == .review ? reviewPrompt(texts, draft: options.draft ?? [], language: language,
                                                      languageName: languageName) : """
        Translate these song lyrics into \(languageName) (\(language)).
        \(songLine)\(guidance)
        - Return a JSON array of exactly \(texts.count) strings, one per input line, in the same order.
        - If a line is already written in \(languageName), or is only sounds or vocalizations, return an empty string for it.
        - Return only the translation, with no line numbers, notes or romanization.

        \(numbered)
        """
        // temperature は既定のまま（Gemini 3 以降は既定より下げると同じ文を繰り返して終わらなくなることがある）。
        // 万一繰り返しても止まるように、出力の長さに上限を付ける
        var generationConfig: [String: Any] = [
            "maxOutputTokens": 8192,
            "responseMimeType": "application/json",
            "responseSchema": options.style == .draftAndEdit
                ? ["type": "ARRAY", "items": ["type": "OBJECT",
                                              "properties": ["draft": ["type": "STRING"], "final": ["type": "STRING"]],
                                              "required": ["draft", "final"],
                                              "propertyOrdering": ["draft", "final"]]]
                : ["type": "ARRAY", "items": ["type": "STRING"]],
        ]
        if let thinking { generationConfig["thinkingConfig"] = thinking }
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": generationConfig,
        ]
        var request = URLRequest(url: URL(string:
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        request.httpMethod = "POST"
        // Flash が遅いときは早めに Flash-Lite に切り替える
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut {
                #if DEBUG
                print("[Gemini] \(model) thinking=\(thinking.map { "\($0)" } ?? "default") → timed out")
                #endif
                throw TranslationError.timedOut
            }
            throw TranslationError.network(0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        #if DEBUG
        print("[Gemini] \(model) thinking=\(thinking.map { "\($0)" } ?? "default") → \(status) \(status == 200 ? "" : String(decoding: data.prefix(1500), as: UTF8.self))")
        #endif
        switch status {
        case 200: break
        case 400 where String(decoding: data, as: UTF8.self).contains("API_KEY_INVALID"):
            throw TranslationError.invalidKey
        case 400 where thinking != nil && String(decoding: data, as: UTF8.self).lowercased().contains("thinking"):
            throw TranslationError.thinkingUnsupported
        case 401, 403: throw TranslationError.invalidKey
        case 429: throw TranslationError.quota
        case 500, 502, 503, 504: throw TranslationError.busy
        default: throw TranslationError.network(status)
        }

        struct Reply: Decodable {
            struct Candidate: Decodable { let content: Content? }
            struct Content: Decodable { let parts: [Part]? }
            struct Part: Decodable { let text: String? }
            let candidates: [Candidate]?
            /// 実際に使われたモデル（別名で頼んだときも、実際のモデル名が入る）
            let modelVersion: String?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        let text = reply?.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? ""
        guard let json = text.data(using: .utf8) else { throw TranslationError.badResponse }
        struct DraftAndEdit: Decodable { let draft: String?; let final: String? }
        let decoded: [String]? = options.style == .draftAndEdit
            ? (try? JSONDecoder().decode([DraftAndEdit].self, from: json))?.map { $0.final ?? "" }
            : try? JSONDecoder().decode([String].self, from: json)
        guard let lines = decoded, lines.count == texts.count else { throw TranslationError.badResponse }
        return Translation(lines: lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                           model: reply?.modelVersion ?? model)
    }
}
