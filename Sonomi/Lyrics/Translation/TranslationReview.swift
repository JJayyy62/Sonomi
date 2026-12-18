import Foundation

/// モデルの返事を読み取り、行ごとに使えるかを確かめる。
/// 意味の良し悪しは見ない。モデルにもう一度読ませて直させると、どの曲でも回数と待ち時間が倍になるため
/// （意味は、訳す前の読み解きと、良いモデルを使うことで確かなものにする）。
/// 機械的に分かる間違い（抜け、訳していない行、訳してしまった感嘆詞、隣の行との混同、繰り返しの暴走）だけを見つけて、その行だけ訳し直す
enum TranslationReview {
    struct Draft: Equatable {
        /// 曲の読み解き（訳し直すときに渡す）
        var reading = ""
        /// 行の番号 → 訳。空文字は、モデルが「訳さなくてよい」とした行
        var lines: [Int: String] = [:]
    }

    /// 返事を読み取る。途中で切れた返事からも、書き終えた行は取り出す
    static func read(_ text: String) -> Draft {
        struct Reply: Decodable {
            struct Line: Decodable { let id: Int; let text: String }
            struct Reading: Decodable { let story: String?; let voice: String?; let phrases: [String]? }
            let reading: Reading?
            let lines: [Line]
        }
        var draft = Draft()
        if let reply = try? JSONDecoder().decode(Reply.self, from: Data(text.utf8)) {
            let reading = reply.reading
            draft.reading = ([reading?.story, reading?.voice].compactMap { $0 } + (reading?.phrases ?? []))
                .joined(separator: "\n")
            for line in reply.lines where draft.lines[line.id] == nil { draft.lines[line.id] = clean(line.text) }
            return draft
        }
        for match in text.matches(of: /\{\s*"id"\s*:\s*\d+\s*,\s*"text"\s*:\s*"(?:[^"\\]|\\.)*"\s*\}/) {
            guard let line = try? JSONDecoder().decode(Reply.Line.self, from: Data(match.output.utf8)),
                  draft.lines[line.id] == nil else { continue }
            draft.lines[line.id] = clean(line.text)
        }
        return draft
    }

    private static func clean(_ text: String) -> String {
        // 歌詞に添えた注記（バックコーラスの「(+ …)」と「{keep: …}」）まで書き写してくることがあるので、取り除く
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacing(/\s*(?:[(（]\+[^)）]*[)）]|\{keep:[^}]*\})/, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// 訳し直す理由
    enum Issue: Equatable {
        /// 訳が無い、訳していない、長すぎるなど、使えない
        case broken
        /// 前の行と同じ訳（2 行を 1 つにまとめてしまっている）
        case merged
        /// 翻訳先の言語でない部分を、訳さずに原文のまま残している（その部分）。ほかの部分の訳は使える
        case keptForeign(String)

        /// 訳し直せなくても、いまの訳を表示してよいか
        var isUsable: Bool {
            switch self {
            case .keptForeign: true
            case .broken, .merged: false
            }
        }
    }

    /// 訳し直す必要のある行の番号（歌詞の順）
    static func problems(in lines: [Int: String], of sheet: LyricSheet, to language: String) -> [Int] {
        let found = issues(in: lines, of: sheet, to: language)
        return sheet.linesToTranslate.map(\.id).filter { found[$0] != nil }
    }

    /// 訳し直す必要のある行と、その理由
    static func issues(in lines: [Int: String], of sheet: LyricSheet, to language: String) -> [Int: Issue] {
        var result: [Int: Issue] = [:]
        var previous: (source: String, text: String)?
        for line in sheet.linesToTranslate {
            let text = lines[line.id]
            let source = line.text
            if isProblem(text, source: source, language: language, title: sheet.title) {
                result[line.id] = .broken
            } else if let text, let previous, !text.isEmpty, text == previous.text,
                      words(source).count >= 3, words(source).isDisjoint(with: words(previous.source)) {
                // 共通の言葉が無い行なのに、前の行と同じ訳：2 行を 1 つにまとめてしまっている
                // （「All the time, yeah」「All the time」のように似た行なら、同じ訳でよい）
                result[line.id] = .merged
            } else if let text, let kept = keptForeign(of: source, in: text, to: language, title: sheet.title) {
                result[line.id] = .keptForeign(kept)
            }
            previous = text.map { (source, $0) }
        }
        return result
    }

    private static func isProblem(_ text: String?, source: String, language: String, title: String) -> Bool {
        guard let text else { return true }
        if text.count > source.count * 8 + 60 { return true }
        // 文字で言語を見分けられない翻訳先（英語・スペイン語など）は、行全体の言語で確かめる
        guard let usesScript = LyricsLanguage.usesScript(of: language, text) else {
            guard words(source).count >= 4 else { return false }
            if text.isEmpty || LyricSheet.normalized(text) == LyricSheet.normalized(source) {
                return !LyricsLanguage.isWritten(source, in: language)
            }
            return false
        }
        // 翻訳先の言語でない言葉が 3 つ以上あるのに、空・翻訳先の文字が無い。
        // 1 行に言語が混ざっていても、翻訳先の言語でない部分は訳すので、行全体が翻訳先の言語かどうかでは決めない
        let foreign = foreignRuns(in: source, to: language, title: title).reduce(0) { $0 + $1.words.count }
        return foreign >= 3 && (text.isEmpty || !usesScript)
    }

    // MARK: 言語の混ざった行

    private enum Script: Equatable { case latin, hangul, kana, han, cyrillic, thai, other }

    private static func script(of character: Character) -> Script? {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return nil }
        switch scalar.value {
        case 0x41...0x24F, 0x1E00...0x1EFF: return .latin
        case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3131...0x318E: return .hangul
        case 0x0400...0x04FF: return .cyrillic
        case 0x0E00...0x0E7F: return .thai
        default:
            if LyricsLanguage.isKana(scalar) { return .kana }
            if LyricsLanguage.isHan(scalar) { return .han }
            return .other
        }
    }

    /// 翻訳先の言語の文字。nil は、文字で見分けられない言語（ラテン文字の言語）
    private static func scripts(of language: String) -> Set<Script>? {
        switch language {
        case "ja": [.kana, .han]
        case "zh-Hans", "zh-Hant": [.han]
        // 韓国語の歌詞に漢字はまず出てこないが、出てきても訳し残しとはみなさない
        case "ko": [.hangul, .han]
        case "ru": [.cyrillic]
        case "th": [.thai]
        default: nil
        }
    }

    /// 原文のうち、翻訳先の言語の文字で書かれていない部分（同じ文字の続くところ）と、その言葉。
    /// 訳さずに残してよい言葉は数えない：感嘆詞、曲名の言葉（「Bling-Bang-Bang-Born」のようなフック）、
    /// 擬音（「Bling-Bang」のようにハイフンでつないだもの、「Bang Bang」のように重ねたもの）。
    /// 翻訳先がラテン文字の言語なら、文字では分からないので空
    static func foreignRuns(in source: String, to language: String,
                            title: String = "") -> [(script: String, words: [String])] {
        guard let target = scripts(of: language) else { return [] }
        var runs: [(script: Script, text: String)] = []
        for character in source {
            if let script = script(of: character) {
                if runs.last?.script == script { runs[runs.count - 1].text.append(character) }
                else { runs.append((script, String(character))) }
            } else if !runs.isEmpty {
                runs[runs.count - 1].text.append(character)
            }
        }
        let titleWords = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        func letters(_ token: Substring) -> [String] {
            token.split { !$0.isLetter && $0 != "'" && $0 != "’" }.map(String.init)
        }
        return runs.filter { !target.contains($0.script) && $0.script != .other }.compactMap { run in
            let tokens = run.text.split(whereSeparator: \.isWhitespace)
                .filter { letters($0).count == 1 } // ハイフンでつないだ擬音（Bling-Bang、Ra-ta-ta）は除く
                .map { letters($0)[0] }
            let words = tokens.enumerated().filter { index, word in
                let lower = word.lowercased()
                let isDoubled = (index > 0 && tokens[index - 1].lowercased() == lower)
                    || (index + 1 < tokens.count && tokens[index + 1].lowercased() == lower)
                return !isDoubled && !titleWords.contains(lower) && !Interjections.isOnly(word)
            }.map(\.element)
            return words.isEmpty ? nil : (String(describing: run.script), words)
        }
    }

    /// 原文の、翻訳先の言語でない部分が、訳に原文のまま残っていれば、その部分。
    /// 「待っていたの All this time」（韓国語の行の英語の部分）、「ずっと待っていたの」に残った「기다렸지」など。
    /// - 英語などラテン文字の部分：2 語以上続けて残っているか、小文字で書かれた 1 語が残っている
    ///   （大文字で始まる 1 語は名前のことが多いので残してよい）。ラテン文字だけの行は 3 語から
    ///   （「Grey Poupon」のような名前は残ることがある）
    /// - ハングルなどほかの文字の部分：2 文字以上残っている
    static func keptForeign(of source: String, in text: String, to language: String, title: String = "") -> String? {
        let runs = foreignRuns(in: source, to: language, title: title)
        guard !runs.isEmpty else { return nil }
        let isMixed = Set(source.compactMap(script(of:)).map { $0 == .kana ? .han : $0 }).count > 1
        let translated = text.lowercased()
        let translatedWords = translated.matches(of: /[\p{L}'’]+/).map { String($0.output) }
        for run in runs {
            if run.script == "latin" {
                let lower = run.words.map { $0.lowercased() }
                let span = isMixed ? 2 : 3
                if lower.count >= span {
                    for start in 0...(lower.count - span) {
                        let phrase = lower[start..<(start + span)]
                        if translatedWords.count >= span, (0...(translatedWords.count - span)).contains(where: {
                            translatedWords[$0..<($0 + span)].elementsEqual(phrase)
                        }) {
                            return run.words[start..<(start + span)].joined(separator: " ")
                        }
                    }
                }
                if isMixed, let word = run.words.first(where: {
                    $0.count >= 3 && $0 == $0.lowercased() && translatedWords.contains($0)
                }) { return word }
            } else {
                let letters = run.words.joined()
                let kept = translated.filter { letters.contains($0) && script(of: $0) != nil
                    && String(describing: script(of: $0)!) == run.script }
                if kept.count >= 2 { return run.words.joined(separator: " ") }
            }
        }
        return nil
    }

    /// 行に出てくる言葉（同じ言葉は 1 つ）。空白で区切らない漢字・かなは 2 文字ずつに区切る
    private static func words(_ text: String) -> Set<String> {
        func isUnspaced(_ character: Character) -> Bool {
            character.unicodeScalars.contains { LyricsLanguage.isKana($0) || LyricsLanguage.isHan($0) }
        }
        var result: Set<String> = []
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }) {
            let letters = Array(word)
            guard letters.contains(where: isUnspaced) else {
                result.insert(String(word))
                continue
            }
            for start in stride(from: 0, to: letters.count, by: 2) {
                result.insert(String(letters[start..<min(start + 2, letters.count)]))
            }
        }
        return result
    }

    /// 画面に出す訳だけを残す（空の行と、原文と同じ行は出さない）
    static func displayable(_ lines: [Int: String], of sheet: LyricSheet) -> [Int: String] {
        var result: [Int: String] = [:]
        for line in sheet.lines {
            guard let text = lines[line.id], !text.isEmpty,
                  LyricSheet.normalized(text) != LyricSheet.normalized(line.text) else { continue }
            result[line.id] = text
        }
        return result
    }
}
