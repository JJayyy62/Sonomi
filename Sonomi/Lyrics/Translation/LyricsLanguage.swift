import Foundation
import NaturalLanguage

/// 歌詞の行が何語で書かれているかの判定
enum LyricsLanguage {
    /// 翻訳先の言語の行がこの割合以上あれば、その言語の曲とみなして訳さない
    private static let targetShareToSkip = 0.2

    /// 訳す必要があるか。翻訳先の言語の行が 2 割以上あれば訳さない
    ///
    /// 歌詞全体の主な言語だけで決めると、英語の混ざった日本語の曲が「英語」と判定されて訳されてしまう。
    /// そのため 1 行ずつ言語を見て、翻訳先の言語で書かれた行の割合で決める。
    static func needsTranslation(_ texts: [String], to language: String) -> Bool {
        let lines = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in line.unicodeScalars.contains { CharacterSet.letters.contains($0) } }
        guard !lines.isEmpty else { return false }
        let inTarget = lines.filter { isWritten($0, in: language) }.count
        return Double(inTarget) / Double(lines.count) < targetShareToSkip
    }

    /// その言語で書かれた行か。
    /// 日本語はかな（ひらがな・カタカナ）を含む行を日本語とみなす（短い行でも確実に判定できる）
    static func isWritten(_ line: String, in language: String) -> Bool {
        if language == "ja", line.unicodeScalars.contains(where: isKana) { return true }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(line)
        guard let dominant = recognizer.dominantLanguage?.rawValue else { return false }
        // NaturalLanguage は中国語を "zh-Hans" / "zh-Hant" で返す。ほかは言語コードで比べる
        if language.hasPrefix("zh") || dominant.hasPrefix("zh") { return dominant == language }
        return dominant.split(separator: "-").first == language.split(separator: "-").first
    }

    /// 同じ言語か（"en-US" と "en"、"zh-CN" と "zh-Hans" は同じ。"zh-Hans" と "zh-Hant" は違う）
    static func isSameLanguage(_ a: String, _ b: String) -> Bool {
        let first = Locale.Language(identifier: a).maximalIdentifier
        let second = Locale.Language(identifier: b).maximalIdentifier
        let (x, y) = (Locale.Language(identifier: first), Locale.Language(identifier: second))
        guard let code = x.languageCode, code == y.languageCode else { return false }
        return x.script == nil || y.script == nil || x.script == y.script
    }

    /// その言語の文字を含むか。ラテン文字の言語は、ほかの言語と文字では区別できないので nil
    static func usesScript(of language: String, _ text: String) -> Bool? {
        let scalars = text.unicodeScalars
        switch language {
        case "ja": return scalars.contains { isKana($0) || isHan($0) }
        case "zh-Hans", "zh-Hant": return scalars.contains(where: isHan)
        case "ko": return scalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }
        case "ru": return scalars.contains { (0x0400...0x04FF).contains($0.value) }
        case "th": return scalars.contains { (0x0E00...0x0E7F).contains($0.value) }
        default: return nil
        }
    }

    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3041...0x309F, 0x30A1...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: true
        default: false
        }
    }

    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: true
        default: false
        }
    }
}
