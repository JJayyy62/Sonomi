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

    /// 訳し直す必要のある行の番号（歌詞の順）
    static func problems(in lines: [Int: String], of sheet: LyricSheet, to language: String) -> [Int] {
        var result: [Int] = []
        var previous: (source: String, text: String)?
        for line in sheet.linesToTranslate {
            let text = lines[line.id]
            if isProblem(text, source: line.parts.core, language: language)
                || text.map({ losesSound($0, of: line) }) ?? false {
                result.append(line.id)
            } else if let text, let previous, !text.isEmpty, text == previous.text,
                      words(line.parts.core).count >= 3, words(line.parts.core).isDisjoint(with: words(previous.source)) {
                // 共通の言葉が無い行なのに、前の行と同じ訳：2 行を 1 つにまとめてしまっている
                // （「All the time, yeah」「All the time」のように似た行なら、同じ訳でよい）
                result.append(line.id)
            }
            previous = text.map { (line.parts.core, $0) }
        }
        return result
    }

    /// 訳はあるが、行の途中の感嘆詞が消えたり訳されたりしているか
    static func losesSound(_ text: String, of line: LyricSheet.Line) -> Bool {
        !text.isEmpty && !line.parts.keepsInside(text)
    }

    private static func isProblem(_ text: String?, source: String, language: String) -> Bool {
        guard let text else { return true }
        let isSubstantial = words(source).count >= 4
        if text.isEmpty {
            // 掛け声でも翻訳先の言語でもないのに空
            return isSubstantial && !LyricsLanguage.isWritten(source, in: language)
        }
        if text.count > source.count * 8 + 60 { return true }
        guard isSubstantial else { return false }
        if LyricSheet.normalized(text) == LyricSheet.normalized(source) {
            return !LyricsLanguage.isWritten(source, in: language)
        }
        guard let usesScript = LyricsLanguage.usesScript(of: language, text) else { return false }
        return !usesScript || keepsPhrase(of: source, in: text)
    }

    /// 原文のラテン文字の言葉が 3 語以上続けて残っているか（「待っていたの All this time」のような訳し残し）。
    /// 感嘆詞は残してよいので数えない。固有名詞は残ることがあるので、2 語までは見逃す
    private static func keepsPhrase(of source: String, in text: String) -> Bool {
        func latinWords(_ text: String) -> [String] {
            text.lowercased().matches(of: /[\p{Latin}'’]+/).map { String($0.output) }
                .filter { !Interjections.isOnly($0) }
        }
        let kept = latinWords(text)
        guard kept.count >= 3 else { return false }
        let original = " " + latinWords(source).joined(separator: " ") + " "
        return (0...(kept.count - 3)).contains {
            original.contains(" " + kept[$0..<($0 + 3)].joined(separator: " ") + " ")
        }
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

    /// 画面に出す訳だけを残す（空の行と、原文と同じ行は出さない）。切り離しておいた感嘆詞は、ここで付け直す
    static func displayable(_ lines: [Int: String], of sheet: LyricSheet, to language: String) -> [Int: String] {
        var result: [Int: String] = [:]
        for line in sheet.lines {
            guard let text = lines[line.id], !text.isEmpty,
                  LyricSheet.normalized(text) != LyricSheet.normalized(line.parts.core) else { continue }
            result[line.id] = line.parts.wrapping(text, in: language)
        }
        return result
    }
}
