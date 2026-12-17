import Foundation

/// モデルの返事を読み取り、行ごとに使えるかを確かめる。
/// 意味の良し悪しは見ない。モデルにもう一度読ませて直させると、どの曲でも回数と待ち時間が倍になるため
/// （意味は、訳す前の読み解きと、良いモデルを使うことで確かなものにする）。
/// 機械的に分かる間違い（抜け、訳していない行、隣の行との混同、繰り返しの暴走）だけを見つけて、その行だけ訳し直す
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
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// 訳し直す必要のある行の番号（歌詞の順）
    static func problems(in lines: [Int: String], of sheet: LyricSheet, to language: String) -> [Int] {
        var result: [Int] = []
        var previous: (source: String, text: String)?
        for line in sheet.linesToTranslate {
            let text = lines[line.id]
            if isProblem(text, source: line.text, language: language) {
                result.append(line.id)
            } else if let text, let previous, !text.isEmpty, text == previous.text,
                      words(line.text).count >= 3, words(line.text).isDisjoint(with: words(previous.source)) {
                // 共通の言葉が無い行なのに、前の行と同じ訳：2 行を 1 つにまとめてしまっている
                // （「All the time, yeah」「All the time」のように似た行なら、同じ訳でよい）
                result.append(line.id)
            }
            previous = text.map { (line.text, $0) }
        }
        return result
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
        return LyricsLanguage.usesScript(of: language, text) == false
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
        let sources = Dictionary(uniqueKeysWithValues: sheet.lines.map { ($0.id, LyricSheet.normalized($0.text)) })
        return lines.filter { id, text in
            guard let source = sources[id] else { return false }
            return !text.isEmpty && LyricSheet.normalized(text) != source
        }
    }
}
