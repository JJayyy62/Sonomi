import CryptoKit
import Foundation

/// 歌詞の翻訳の頼み方。
///
/// 1 回の依頼で、まず曲全体の読み解き（誰が誰に歌っているか、気持ちの流れ、口調、慣用句や言葉遊び）を書かせ、
/// それを踏まえて各行を訳させる。読み解きを訳より先に書かせることで、後の行で分かることや曲全体の調子が
/// 最初の行の訳にも効き、人称や口調が途中で揺れにくい
enum TranslationPrompt {
    // MARK: 決まりごと

    static func instructions(for language: String) -> String {
        let name = englishName(language)
        return """
        You translate song lyrics into \(name) (\(language)). You are both a careful reader of the original language and a lyricist whose native language is \(name). Your translation is shown in small type under each original line while the song plays: the listener hears the original and reads your line at the same moment.

        # Read first
        Read the whole song before translating any of it, then write down your reading: who is speaking and to whom, what has happened between them, how the feeling moves from the first line to the last, and how the singer talks. Note the phrases that a word-for-word translation would get wrong: idioms, slang and its abbreviations, wordplay, double meanings, irony, cultural references, recurring images, and words whose sense only becomes clear later in the song. Work only from the lyrics you are given. The title and artist are background and may be inaccurate.

        # Translate
        - Say what the line says. Everything in the line is in your translation, and nothing else is: no added feelings, reasons, intensifiers, images or explanations. What the singer leaves unsaid stays unsaid.
        - Carry the feeling at the same strength, neither harsher nor softer. Understatement stays understated, bluntness stays blunt, and crude, playful, sarcastic or tender lines stay that way.
        - Make it read as if it had been written in \(name). When the literal wording sounds translated, ask what a native songwriter would write to mean the same thing. If fidelity and smoothness pull apart, keep the meaning and look for another natural wording.
        - Translate idioms and slang by what they mean here. Keep metaphors and images as images. Recreate wordplay when \(name) allows it without changing the meaning; otherwise keep the sense that matters most to the song.
        - Where the original is open (who is meant, their gender, literal or figurative, past or present), stay just as open instead of choosing for the listener.
        - Keep one voice. Use the pronouns, forms of address and speech level you settled on for each singer, and change them only where the song itself shifts. Render recurring lines and key words the same way each time.

        # Line by line
        - The translation for an id says what that line says, because the listener hears that line as they read it. Never move, merge, split or skip lines, and never trade content between neighbouring lines, even when \(name) would order the sentence differently. Rebuild the sentence instead: let a line stand as a fragment, or pick up the earlier line with a pronoun. For example, "雨に濡れた / 手紙を捨てた" is "Soaked by the rain / That letter, I threw it away", not "I threw away the letter / That was soaked by the rain"; and "I threw away the letter / That was soaked by the rain" is "捨てたんだ あの手紙を / 雨に濡れたままの", not "雨に濡れた / 手紙を捨てた".
        - A sentence often runs over several lines. Let the translated lines run on too: leave a line grammatically open and let the next one continue it, so that reading down the page gives natural \(name), while each line still carries its own part.
        - Keep each line about as brief as the original. Do not end lines with a period or comma, and use quotation marks only where the original has them.
        - Return an empty string only when a line is nothing but vocal sounds, or is already entirely in \(name). Translate a mixed-language line as a whole.
        \(notes[language].map { "\n# \(name)\n\($0)\n" } ?? "")
        # Input format
        Each line is "[id] text". A blank line separates stanzas. "(+ …)" is a backing vocal sung with the line, given only as context. "A:" and "B:" mark two different singers. "[id = n]" marks a repeat that reuses the translation of line n: do not return it. "{keep: ooh}" lists vocal sounds inside that line: write them in the translation exactly as spelled there, and translate all the other words. The note itself is not part of the lyrics.
        """
    }

    /// 言語ごとの注意（その言語への訳で、直訳らしさや不統一が出やすいところ）
    static let notes: [String: String] = [
        "ja": """
        - Leave out pronouns wherever Japanese would. When one is needed, pick the first and second person that suit this singer (僕, 俺, 私, あたし; 君, あなた, お前…) and keep to them. Do not scatter あなた, 彼 or 彼女 where the English only needs them for grammar.
        - Use plain speech unless the singer is clearly being polite, and let the feeling show in the sentence endings. Avoid stock gendered endings (〜わ, 〜だわ, 〜のよ, 〜だぜ) unless the way the singer talks, not just their gender, calls for them.
        - Separate phrases inside a line with a single space, as Japanese lyrics and subtitles do, not with 、 or 。
        - Avoid translationese such as 〜することができる, 〜ということ, 〜によって and stacked の. Use katakana only for words Japanese people actually say.
        """,
        "ko": """
        - Choose 반말 or 존댓말 from the relationship in the song and keep it. Leave out pronouns where Korean would, and avoid 당신, 그녀 and 그 where 너, a name or nothing is natural.
        - Avoid translationese such as ~에 의해, ~하는 것, 가지고 있다 and needless plural 들.
        """,
        "zh-Hans": """
        - Write Simplified Chinese as used in Mandarin song lyrics. Avoid strings of 的, 被 passives and unnecessary 你/我/他 carried over from the original.
        """,
        "zh-Hant": """
        - Write Traditional Chinese with Taiwan usage. Avoid strings of 的, 被 passives and unnecessary 你/我/他 carried over from the original.
        """,
        "en": """
        - Use contractions and everyday phrasing. English needs subjects that other languages omit: take them from your reading of the song, and where the original is truly open prefer wording that does not force a choice.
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

        Write your reading, then translate these \(sheet.linesToTranslate.count) lines: \(idList(sheet.linesToTranslate.map(\.id)))
        """
    }

    /// 訳し直しの依頼。ほかの行の訳と揃うよう、曲全体とこれまでの訳を一緒に見せる
    static func repair(_ sheet: LyricSheet, reading: String, translations: [Int: String], ids: [Int]) -> String {
        let missing = Set(ids)
        let lines = sheet.lines.map { line -> String in
            let rendered = render(line, in: sheet)
            if missing.contains(line.id) { return rendered + "\n    → ???" }
            guard let done = translations[line.id], !done.isEmpty, line.repeatOf == nil else { return rendered }
            return rendered + "\n    → \(done)"
        }
        return """
        \(header(sheet))

        Reading of the song: \(reading)

        Most of this song is already translated (shown after "→"). The lines marked "???" came back missing, untranslated or misaligned.

        \(lines.joined(separator: "\n"))

        Translate only these lines, so that they fit with the translations around them: \(idList(ids))
        """
    }

    private static func header(_ sheet: LyricSheet) -> String {
        "Title: \(sheet.title)\nArtist: \(sheet.artist)"
    }

    private static func idList(_ ids: [Int]) -> String { ids.map(String.init).joined(separator: ", ") }

    private static func render(_ line: LyricSheet.Line, in sheet: LyricSheet) -> String {
        let isDuet = sheet.lines.contains(where: \.isSecondVoice)
        let label = line.repeatOf.map { "[\(line.id) = \($0)]" } ?? "[\(line.id)]"
        let singer = isDuet ? (line.isSecondVoice ? "B: " : "A: ") : ""
        let backing = line.backing.isEmpty ? "" : " (+ \(line.backing.trimmingCharacters(in: CharacterSet(charactersIn: "()（） "))))"
        let gap = line.startsStanza && line.id != sheet.lines.first?.id ? "\n" : ""
        let keep = line.parts.inside.isEmpty ? "" : " {keep: \(line.parts.inside.joined(separator: ", "))}"
        return "\(gap)\(label) \(singer)\(line.parts.core)\(backing)\(keep)"
    }

    // MARK: 返事の形

    private static let lines = ModelRequest.OutputShape.array(
        .object([.init(name: "id", shape: .integer("The id of the original line")),
                 .init(name: "text", shape: .string("The translation of that line"))], "One line"),
        "One entry per requested line, in order")

    static let translation = ModelRequest.OutputShape.object([
        .init(name: "reading", shape: .object([
            .init(name: "story", shape: .string("Who speaks to whom, the situation, and how the feeling moves. 2-3 sentences")),
            .init(name: "voice", shape: .string("How the singer talks, and the pronouns, forms of address and speech level to use in the translation. 1-2 sentences")),
            .init(name: "phrases", shape: .array(
                .string("original phrase = what it means here"),
                "Only phrases a word-for-word translation would get wrong. At most 12")),
        ], "Your reading of the whole song")),
        .init(name: "lines", shape: lines),
    ], "The reading and the translation")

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
