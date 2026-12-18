import CryptoKit
import Foundation

/// 歌詞の翻訳の頼み方。
///
/// 1 回の依頼で、まず曲全体の読み解き（誰が誰に歌っているか、気持ちの流れ、口調、慣用句や言葉遊び）を書かせ、
/// それを踏まえて各行を訳させる。読み解きを訳より先に書かせることで、後の行で分かることや曲全体の調子が
/// 最初の行の訳にも効き、人称や口調が途中で揺れにくい
enum TranslationPrompt {
    // MARK: 決まりごと

    /// 曲ごとに毎回送るので、言いたいことを保ったまま短く書く（長いと入力のトークンがかさむ）
    static func instructions(for language: String) -> String {
        let name = englishName(language)
        return """
        You translate song lyrics into \(name) (\(language)) as a native \(name) lyricist. Each translation is shown under its original line while the song plays.

        First write your reading of the whole song: who speaks to whom, what happened, how the feeling moves, how the singer talks, and the phrases a literal translation would get wrong (idioms, slang, wordplay, irony, cultural references). Use only the lyrics; the title and artist may be wrong.

        Rules:
        - Say exactly what the line says. Add nothing (no feelings, reasons or explanations), drop nothing, keep the strength of feeling, and leave open what the original leaves open.
        - Write what a native \(name) songwriter would write. If natural and faithful conflict, keep the meaning and find other natural wording. Idioms and slang by meaning; images stay images.
        - One voice: keep the pronouns, address and speech level you chose. Translate repeated lines and key words the same way.
        - Each id's translation carries only that line's content. Never move, merge or split content across lines, even when \(name) word order differs: use fragments ("雨に濡れた / 手紙を捨てた" → "Soaked by the rain / That letter, I threw it away"). A line may stay grammatically open so reading down flows.
        - About as short as the original. No final period or comma; quotation marks only where the original has them.
        - Translate every line, and every part of a line, that is not in \(name): English lines and phrases in a Korean or Japanese song too ("기다렸어 All this time" becomes one \(name) line meaning "I waited all this time"). Keep only names, the song title and sound words such as "Bling-Bang".
        - Do not translate interjections and vocal sounds (oh, ooh, ah, yeah, hey, whoa, woo, la la…): keep them as spelled, in place. Do not drop or transliterate them.
        - Return an empty string only for a line that is only vocal sounds or already entirely in \(name).
        \(notes[language].map { "\n\(name):\n\($0)\n" } ?? "")
        Input: "[id] text". A blank line starts a stanza. "(+ …)" is a backing vocal, context only. "A:"/"B:" are two singers. "[id = n]" repeats line n: do not return it.
        """
    }

    /// 言語ごとの注意（その言語への訳で、直訳らしさや不統一が出やすいところ）
    static let notes: [String: String] = [
        "ja": """
        - Omit pronouns where Japanese would; keep one first and second person that suit the singer (僕/俺/私/あたし, 君/あなた/お前). No needless あなた/彼/彼女.
        - Plain speech; feeling in sentence endings. Avoid stock gendered endings (〜わ, 〜のよ, 〜だぜ) unless the singer's manner calls for them.
        - Separate phrases with a space, not 、 or 。
        - No translationese (〜することができる, 〜ということ, stacked の); katakana only for words Japanese people say.
        """,
        "ko": """
        - Pick 반말 or 존댓말 from the relationship and keep it. Omit pronouns where Korean would; avoid 당신/그녀/그 where 너, a name or nothing fits.
        - No translationese (~에 의해, ~하는 것, 가지고 있다, needless 들).
        """,
        "zh-Hans": """
        - Write Simplified Chinese as used in Mandarin song lyrics. Avoid strings of 的, 被 passives and unnecessary 你/我/他 carried over from the original.
        """,
        "zh-Hant": """
        - Write Traditional Chinese with Taiwan usage. Avoid strings of 的, 被 passives and unnecessary 你/我/他 carried over from the original.
        """,
        "en": """
        - Contractions and everyday phrasing. Take omitted subjects from your reading; where the original is open, avoid forcing a choice.
        """,
        "es": "- Use tú unless the song is formal, drop subject pronouns, and avoid forcing the singer's or listener's gender when the song does not reveal it.",
        "fr": "- Settle on tu or vous and keep it, use spoken French where the song is spoken in tone, and avoid forcing a gender the song does not reveal.",
        "de": "- Use du unless the song is formal, and prefer spoken word order and verbs to noun-heavy phrasing.",
        "it": "- Use tu unless the song is formal, drop subject pronouns, and avoid forcing a gender the song does not reveal.",
        "pt": "- Use Brazilian Portuguese with você/te as in everyday speech, and avoid forcing a gender the song does not reveal.",
        "ru": "- Settle on ты or вы and keep it. Past-tense verbs reveal gender: where the song does not, prefer wording that avoids it.",
        "th": "- Choose one pair of pronouns that suits the relationship (ฉัน/เธอ, ผม/คุณ…) and keep it. Leave pronouns and ครับ/ค่ะ out where Thai lyrics would.",
        "vi": "- Choose one pair of pronouns that suits the relationship (anh/em, tôi/bạn, mình/cậu…) and keep it throughout.",
        "id": "- Use aku/kamu unless the song is formal, and everyday wording rather than textbook Indonesian.",
    ]

    // MARK: 曲

    static func translate(_ sheet: LyricSheet) -> String {
        """
        \(header(sheet))

        \(sheet.lines.map { render($0, in: sheet) }.joined(separator: "\n"))

        Write your reading, then translate every line except the "[id = n]" repeats.
        """
    }

    /// 訳し直しの依頼。曲の読み解きと、直す行の前後 2 行（とその訳）だけを見せる（曲全体を送り直すと入力がかさむ）。
    /// `hints`：前回、訳さずに残した部分（行の番号 → その部分）
    static func repair(_ sheet: LyricSheet, reading: String, translations: [Int: String], ids: [Int],
                       hints: [Int: String] = [:]) -> String {
        let missing = Set(ids)
        let shown = Set(sheet.lines.indices.filter { missing.contains(sheet.lines[$0].id) }
            .flatMap { max($0 - 2, 0)...min($0 + 2, sheet.lines.count - 1) })
        var lines: [String] = []
        for index in sheet.lines.indices where shown.contains(index) {
            if index > 0, !shown.contains(index - 1) { lines.append("…") }
            let line = sheet.lines[index]
            let rendered = render(line, in: sheet).trimmingCharacters(in: .newlines)
            if missing.contains(line.id) {
                let hint = hints[line.id].map { " (\"\($0)\" was left untranslated)" } ?? ""
                lines.append(rendered + "\n    → ???" + hint)
            } else if let done = translations[line.id], !done.isEmpty, line.repeatOf == nil {
                lines.append(rendered + "\n    → \(done)")
            } else {
                lines.append(rendered)
            }
        }
        return """
        \(header(sheet))

        Reading of the song: \(reading)

        Excerpts, with translations after "→". Translate the lines marked "???" so they fit around them: \(idList(ids))

        \(lines.joined(separator: "\n"))
        """
    }

    private static func header(_ sheet: LyricSheet) -> String {
        "Title: \(sheet.title)\nArtist: \(sheet.artist)"
    }

    private static func idList(_ ids: [Int]) -> String { ids.map(String.init).joined(separator: ", ") }

    private static func render(_ line: LyricSheet.Line, in sheet: LyricSheet) -> String {
        let isDuet = sheet.lines.contains(where: \.isSecondVoice)
        // 繰り返しの行は、本文を送らない（同じ行の訳を使うので、どこで繰り返すかだけ分かればよい）
        if let first = line.repeatOf {
            let gap = line.startsStanza && line.id != sheet.lines.first?.id ? "\n" : ""
            return "\(gap)[\(line.id) = \(first)]"
        }
        let label = "[\(line.id)]"
        let singer = isDuet ? (line.isSecondVoice ? "B: " : "A: ") : ""
        let backing = line.backing.isEmpty ? "" : " (+ \(line.backing.trimmingCharacters(in: CharacterSet(charactersIn: "()（） "))))"
        let gap = line.startsStanza && line.id != sheet.lines.first?.id ? "\n" : ""
        return "\(gap)\(label) \(singer)\(line.text)\(backing)"
    }

    // MARK: 返事の形

    private static let lines = ModelRequest.OutputShape.array(
        .object([.init(name: "id", shape: .integer("Line id")),
                 .init(name: "text", shape: .string("Translation"))], "Line"),
        "One per line, in order")

    static let translation = ModelRequest.OutputShape.object([
        .init(name: "reading", shape: .object([
            .init(name: "story", shape: .string("Who speaks to whom, situation, emotional arc. 2-3 sentences")),
            .init(name: "voice", shape: .string("Singer's tone; pronouns and speech level to use. 1-2 sentences")),
            .init(name: "phrases", shape: .array(
                .string("phrase = meaning here"),
                "Phrases a literal translation would get wrong. Max 12")),
        ], "Reading of the song")),
        .init(name: "lines", shape: lines),
    ], "Reading and translation")

    static let repaired = ModelRequest.OutputShape.object([.init(name: "lines", shape: lines)], "The translation")

    // MARK: 版

    /// 頼み方の指紋。決まりごとか返事の形を変えると自動で変わるので、保存した訳の照合に入れておけば、
    /// 以前の頼み方で訳した結果が新しい頼み方の訳として使われることがない
    static func fingerprint(for language: String) -> String {
        let text = instructions(for: language) + "\(translation)"
        return String(SHA256.hash(data: Data(text.utf8)).hexString.prefix(16))
    }

    private static func englishName(_ language: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
    }
}
