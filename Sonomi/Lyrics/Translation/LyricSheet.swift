import CryptoKit
import Foundation

/// 翻訳に渡す 1 曲分の歌詞。
///
/// `LyricLine` から、曲を理解するのに要る情報（段落の切れ目、歌い手の交代、バックコーラス、繰り返し）を取り出す。
/// 行は `LyricLine.id` で呼び、訳もこの番号で受け取る。配列の順番では対応付けないので、
/// 訳が抜けたり順番が変わったりしても、ほかの行にずれない
struct LyricSheet: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        /// `LyricLine.id`
        let id: Int
        let text: String
        /// 一緒に歌われるバックコーラス（訳さず、文脈として渡す）
        let backing: String
        /// 2 人目の歌い手の行か
        let isSecondVoice: Bool
        /// 前の行との間が空いている（段落の始まり）
        let startsStanza: Bool
        /// 前後の行まで同じ行が前にあれば、その番号。訳はその行のものを使う（サビの繰り返しなど）。
        /// 前後が違うときは、文のつながりが変わることがあるので、繰り返しとみなさない
        var repeatOf: Int?
        /// 前後の感嘆詞を切り離したもの。`core` だけを訳す
        let parts: Interjections.Parts

        init(id: Int, text: String, backing: String = "", isSecondVoice: Bool = false, startsStanza: Bool = false) {
            (self.id, self.text, self.backing) = (id, text, backing)
            (self.isSecondVoice, self.startsStanza) = (isSecondVoice, startsStanza)
            parts = Interjections.split(text)
        }
    }

    let title: String
    let artist: String
    let lines: [Line]

    /// 歌い終わりから次の行までこれだけ（秒）空いていれば、段落の切れ目とみなす
    private static let stanzaGap: Double = 2.5

    init(title: String, artist: String, lyrics: [LyricLine]) {
        self.title = title
        self.artist = artist
        var lines: [Line] = []
        var previousEnd: Double?
        var afterInterlude = true
        for lyric in lyrics {
            let text = lyric.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 間奏と、バックコーラスだけの行は訳さない
            guard !text.isEmpty else {
                if lyric.isInterlude { afterInterlude = true }
                continue
            }
            // 感嘆詞だけの行も訳さない（原文だけを見せる）
            if Interjections.isOnly(text) {
                if let end = previousEnd, lyric.time - end >= Self.stanzaGap { afterInterlude = true }
                previousEnd = lyric.endTime
                continue
            }
            let gap = previousEnd.map { lyric.time - $0 } ?? 0
            lines.append(Line(id: lyric.id, text: text, backing: lyric.backgroundText,
                              isSecondVoice: lyric.side == .trailing,
                              startsStanza: afterInterlude || gap >= Self.stanzaGap))
            previousEnd = lyric.endTime
            afterInterlude = false
        }
        self.lines = Self.markingRepeats(lines)
    }

    private static func markingRepeats(_ lines: [Line]) -> [Line] {
        var firstSeen: [[String]: Int] = [:]
        let keys = lines.map { normalized($0.text) }
        return lines.enumerated().map { index, line in
            let context = [index > 0 ? keys[index - 1] : "", keys[index], index + 1 < keys.count ? keys[index + 1] : ""]
            var line = line
            if let first = firstSeen[context] { line.repeatOf = first } else { firstSeen[context] = line.id }
            return line
        }
    }

    /// 大文字・小文字と空白の違いを除いた文字列（同じ行かを比べるため）
    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var texts: [String] { lines.map(\.text) }
    /// 訳してもらう行（繰り返しを除く）
    var linesToTranslate: [Line] { lines.filter { $0.repeatOf == nil } }

    /// 歌詞の中身の指紋。行の番号・本文など、訳に関わるものが変われば変わる（保存した訳の照合に使う）
    var fingerprint: String {
        let parts = [title, artist] + lines.map {
            "\($0.id)\u{1F}\($0.text)\u{1F}\($0.backing)\u{1F}\($0.isSecondVoice)\u{1F}\($0.startsStanza)"
        }
        return SHA256.hash(data: Data(parts.joined(separator: "\u{1E}").utf8)).hexString
    }

    /// 繰り返しの行に、最初に出てきた行の訳を入れる
    func fillingRepeats(_ translations: [Int: String]) -> [Int: String] {
        var result = translations
        for line in lines {
            if let source = line.repeatOf { result[line.id] = translations[source] }
        }
        return result
    }
}
