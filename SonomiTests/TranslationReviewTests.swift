import Foundation
import Testing
@testable import Sonomi

struct TranslationReviewTests {
    private func sheet(_ texts: [String]) -> LyricSheet {
        LyricSheet(title: "", artist: "", lyrics: texts.enumerated().map {
            LyricLine(id: $0.offset + 1, time: Double($0.offset), text: $0.element)
        })
    }

    @Test func readsReadingAndLinesByID() {
        let draft = TranslationReview.read("""
        {"reading":{"story":"S","voice":"V","phrases":["p"]},
         "lines":[{"id":2,"text":" two \\n lines "},{"id":1,"text":"one"},{"id":1,"text":"again"}]}
        """)
        #expect(draft.reading == "S\nV\np")
        #expect(draft.lines == [1: "one", 2: "two   lines"])
    }

    @Test func salvagesFinishedLinesFromACutOffReply() {
        let draft = TranslationReview.read("""
        {"reading":{"story":"S"},"lines":[{"id": 1, "text": "say \\"hi\\""}, {"id":2,"text":"b"},{"id":3,"te
        """)
        #expect(draft.lines == [1: "say \"hi\"", 2: "b"])
    }

    @Test func readsNothingFromGarbage() {
        #expect(TranslationReview.read("sorry").lines.isEmpty)
    }

    @Test func flagsMissingUntranslatedAndMergedLines() {
        let song = sheet(["I walk this empty street tonight", "You were always on my mind",
                          "Nothing ever lasts for long here", "I never wanted to let go", "Ooh ooh ooh"])
        let problems = TranslationReview.problems(in: [
            1: "今夜 誰もいない通りを歩く", 2: "You were always on my mind",
            3: "ずっとは続かない", 4: "ずっとは続かない", 5: "",
        ], of: song, to: "ja")
        #expect(problems == [2, 4])
        #expect(TranslationReview.problems(in: [:], of: song, to: "ja") == [1, 2, 3, 4])
    }

    @Test func flagsSubstantialLinesLeftEmptyAndRunaways() {
        let song = sheet(["I walk this empty street tonight", "Baby"])
        #expect(TranslationReview.problems(in: [1: "", 2: String(repeating: "ねえ", count: 80)], of: song, to: "ja")
            == [1, 2])
    }

    @Test func acceptsEmptyForLinesAlreadyInTheTargetLanguage() {
        let song = sheet(["I can't stop thinking about you tonight", "사랑해"])
        #expect(TranslationReview.problems(in: [1: "", 2: "I love you"], of: song, to: "en").isEmpty)
    }

    @Test func acceptsRepeatedTranslationsOfRepeatedLines() {
        let song = sheet(["Stay with me one more night", "Stay with me one more night", "ok"])
        #expect(TranslationReview.problems(in: [1: "もう一晩そばにいて", 2: "もう一晩そばにいて", 3: "うん"],
                                           of: song, to: "ja").isEmpty)
    }

    @Test func acceptsTheSameTranslationForNearlyIdenticalLines() {
        let song = sheet(["Do you think about me all the time, yeah", "Think about me all the time", "ok"])
        #expect(TranslationReview.problems(in: [1: "いつも私を想ってる", 2: "いつも私を想ってる", 3: "うん"],
                                           of: song, to: "ja").isEmpty)
    }

    @Test func flagsForeignPhrasesLeftInTheTranslation() {
        let song = sheet(["기다렸지 All this time", "I really (oh, oh, oh) miss you", "Sipping on Grey Poupon tonight"])
        #expect(TranslationReview.problems(in: [1: "待っていたの All this time", 2: "Oh, oh, oh 本当に会いたい",
                                                3: "今夜は Grey Poupon を味わう"], of: song, to: "ja") == [1])
    }

    @Test func showsOnlyRealTranslationsOfKnownLines() {
        let song = sheet(["Baby", "Hello", "Na na"])
        #expect(TranslationReview.displayable([1: "baby", 2: "こんにちは", 3: "", 99: "?"], of: song, to: "ja") == [2: "こんにちは"])
    }
}

struct InterjectionsTests {
    @Test func recognisesLinesOfSoundsOnly() {
        for text in ["Oh, oh", "Ooh yeah", "Whoa-oh-oh", "Yeahhh", "La la la", "Hey! Ah, mmm", "Woo!", "Wooo-hoo", "Ow!",
                     "Hee-hee", "Aaow", "Uh-huh", "Hoo", "Shamone", "Ha ha ha", "Sha-la-la", "Oh-oh, oh-no-no",
                     "Dy-na-na-na, na-na, eh", "Mmm, mmm, ba, da", "Du-du-du", "Wow", "Ya-ya-ya, ya-yeah", "Wah", "Ma ma se, ma ma sa, ma ma coo sa"] {
            #expect(Interjections.isOnly(text), "\(text)")
        }
        for text in ["Oh baby", "Hello", "Do it", "No, no", "Way", "Who", "♪", "La", "ああ 君を", "Ha", "Ho", "He",
                     "Du, du", "Ya, ya", "Mama say", "Da", "Bam-bam", "Why", "How", "Woman", "She", "So"] {
            #expect(!Interjections.isOnly(text), "\(text)")
        }
    }

    @Test func dropsNotesCopiedFromTheInput() {
        let reply = #"{"lines":[{"id":1,"text":"痛みは雷鳴 (+ Yeah, yeah)"},{"id":2,"text":"言った ooh {keep: ooh}"},{"id":3,"text":"君 (僕)"}]}"#
        #expect(TranslationReview.read(reply).lines == [1: "痛みは雷鳴", 2: "言った ooh", 3: "君 (僕)"])
    }

    @Test func splitsWoo() {
        #expect(Interjections.split("It, it make me feel like, woo!") == .init(core: "It, it make me feel like", tail: "woo!"))
        #expect(Interjections.split("Du, du hast mich") == .init(core: "Du, du hast mich"))
    }

    @Test func asksToKeepSoundsInsideALine() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            LyricLine(id: 1, time: 0, text: "I said, ooh, I'm blinded by the lights")])
        #expect(TranslationPrompt.translate(sheet).contains("[1] I said, ooh, I'm blinded by the lights {keep: ooh}"))
        #expect(TranslationReview.problems(in: [1: "言ったんだ ああ 光に目がくらむ"], of: sheet, to: "ja") == [1])
        #expect(TranslationReview.problems(in: [1: "言ったんだ Ooh 光に目がくらむ"], of: sheet, to: "ja").isEmpty)
    }

    @Test func splitsSoundsFromBothEnds() {
        #expect(Interjections.split("Oh, oh, I miss you, yeah") == .init(lead: "Oh, oh", core: "I miss you", tail: "yeah"))
        #expect(Interjections.split("Do you love me? Yeah!") == .init(core: "Do you love me?", tail: "Yeah!"))
        #expect(Interjections.split("널 좋아한다고 Woah, woah, woah") == .init(core: "널 좋아한다고", tail: "Woah, woah, woah"))
        #expect(Interjections.split("La la la I can't hear") == .init(lead: "La la la", core: "I can't hear"))
        #expect(Interjections.split("I miss you (oh yeah)") == .init(core: "I miss you", tail: "(oh yeah)"))
        // 冠詞や、括弧の途中では切らない
        for text in ["La noche es larga", "So say it"] {
            #expect(Interjections.split(text) == .init(core: text), "\(text)")
        }
        #expect(Interjections.split("(Oh I know)") == .init(core: "(Oh I know)", inside: ["oh"]))
    }

    @Test func putsSoundsBackAsWritten() {
        let parts = Interjections.split("Oh, I miss you, yeah")
        #expect(parts.wrapping("会いたい", in: "ja") == "Oh 会いたい yeah")
        #expect(parts.wrapping("te extraño", in: "es") == "Oh, te extraño, yeah")
    }

    @Test func sheetAndDisplayKeepSounds() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            LyricLine(id: 1, time: 0, text: "Oh, yeah"), LyricLine(id: 2, time: 1, text: "Oh, I miss you")])
        #expect(sheet.lines.map(\.id) == [2])
        #expect(TranslationPrompt.translate(sheet).contains("[2] I miss you"))
        #expect(TranslationReview.displayable([2: "会いたい"], of: sheet, to: "ja") == [2: "Oh 会いたい"])
    }
}
