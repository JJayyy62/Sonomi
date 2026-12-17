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
        #expect(TranslationReview.problems(in: [:], of: song, to: "ja") == [1, 2, 3, 4, 5])
    }

    @Test func flagsSubstantialLinesLeftEmptyAndRunaways() {
        let song = sheet(["I walk this empty street tonight", "Hey"])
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

    @Test func showsOnlyRealTranslationsOfKnownLines() {
        let song = sheet(["Baby", "Hello", "Na na"])
        #expect(TranslationReview.displayable([1: "baby", 2: "こんにちは", 3: "", 99: "?"], of: song) == [2: "こんにちは"])
    }
}
