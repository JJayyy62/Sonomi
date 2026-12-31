import Foundation

/// 取得元の歌詞に付いていた訳（LyricsDB の Apple Music の訳、lrc.red の訳）を、表示できる形にする。
/// 人が訳したものなので、あれば Gemini に頼まずに使う
enum ProvidedTranslation {
    /// 訳す行のうち、これだけの割合に訳があれば使う。足りない行は原文だけにする
    static let enoughCoverage = 0.8

    /// - Parameter canTranslate: 訳が足りないとき、代わりに全部を訳せるか（Gemini の API キーなどがあるか）
    static func applying(_ lines: [LyricLine], to language: String, isEnabled: Bool, canTranslate: Bool) -> [LyricLine] {
        func translation(of line: LyricLine) -> String? {
            guard isEnabled, let text = line.translation, !text.isEmpty,
                  line.translationLanguage.map({ LyricsLanguage.isSameLanguage($0, language) }) ?? true,
                  // 「La la la」のように、訳も同じ文字の行には付けない
                  LyricSheet.normalized(text) != LyricSheet.normalized(line.text) else { return nil }
            return text
        }
        var found: [Int: String] = [:]
        /// 同じ行の訳（繰り返しの片方にだけ訳があるとき、もう片方にも付ける）
        var byText: [String: String] = [:]
        for line in lines {
            guard let text = translation(of: line) else { continue }
            found[line.id] = text
            byText[LyricSheet.normalized(line.text)] = byText[LyricSheet.normalized(line.text)] ?? text
        }
        if !found.isEmpty {
            for line in lines where found[line.id] == nil && !line.text.isEmpty {
                found[line.id] = byText[LyricSheet.normalized(line.text)]
            }
            let sheet = LyricSheet(title: "", artist: "", lyrics: lines)
            let covered = sheet.lines.filter { found[$0.id] != nil }.count
            if !LyricsLanguage.needsTranslation(sheet.texts, to: language)
                || (canTranslate && Double(covered) < Double(sheet.lines.count) * enoughCoverage) {
                found = [:]
            }
        }
        return lines.map { line in
            var line = line
            line.translation = found[line.id]
            return line
        }
    }
}
