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

    @Test func findsPartsOfMixedLinesLeftUntranslated() {
        let song = sheet(["말해 줘 Say it back", "그 봄날이 올까, friend?", "널 사랑해 Ditto", "Walk in this 미로",
                          "君のせいで A mi seh crazy", "I miss you so much tonight"])
        let draft = [1: "教えて Say it back", 2: "あの春の日は来るのだろう friend", 3: "君が好き Ditto",
                     4: "この 미로 を歩く", 5: "", 6: "今夜はすごく会いたい"]
        #expect(TranslationReview.issues(in: draft, of: song, to: "ja") ==
                [1: .keptForeign("Say it"), 2: .keptForeign("friend"), 4: .keptForeign("미로"), 5: .broken])
        // 曲名の言葉、擬音、重ねた言葉は残してよい
        let hook = LyricSheet(title: "Bling-Bang-Bang-Born", artist: "", lyrics: [
            LyricLine(id: 1, time: 0, text: "Bling-Bang-Bang, Bling-Bang-Bang-Born"),
            LyricLine(id: 2, time: 1, text: "今夜も三股 Bang Bang"), LyricLine(id: 3, time: 2, text: "愛馬は Green Green")])
        #expect(TranslationReview.issues(in: [1: "Bling-Bang-Bang, Bling-Bang-Bang-Born", 2: "오늘 밤도 세 다리 Bang Bang",
                                              3: "애마는 Green Green"], of: hook, to: "ko").isEmpty)
        // 英語への訳では、英語の部分はそのままでよい
        #expect(TranslationReview.issues(in: [1: "Tell me, say it back", 2: "Will that spring day come, friend?",
                                              3: "I love you, Ditto", 4: "Walk in this maze",
                                              5: "Because of you, a mi seh crazy", 6: ""], of: song, to: "en").isEmpty)
        // 韓国語への訳に残ったハングル以外の部分
        #expect(TranslationReview.issues(in: [1: "너 때문에 A mi seh crazy"], of: sheet(["君のせいで A mi seh crazy"]),
                                         to: "ko") == [1: .keptForeign("A mi")])
    }

    @Test func showsOnlyRealTranslationsOfKnownLines() {
        let song = sheet(["Baby", "Hello", "Na na"])
        #expect(TranslationReview.displayable([1: "baby", 2: "こんにちは", 3: "", 99: "?"], of: song) == [2: "こんにちは"])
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

    @Test func asksTheModelToKeepInterjections() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            LyricLine(id: 1, time: 0, text: "Oh, yeah"), LyricLine(id: 2, time: 1, text: "It make me feel like, woo!")])
        // 感嘆詞だけの行は渡さない。ほかの行は原文のまま渡す（感嘆詞を残すのはモデルに頼む）
        #expect(sheet.lines.map(\.id) == [2])
        #expect(TranslationPrompt.translate(sheet).contains("[2] It make me feel like, woo!"))
        #expect(TranslationPrompt.instructions(for: "ja").contains("Do not translate interjections"))
        // 訳に残った感嘆詞は、訳し残しとみなさない。そのまま表示する
        #expect(TranslationReview.issues(in: [2: "そんな気分にさせる woo!"], of: sheet, to: "ja").isEmpty)
        #expect(TranslationReview.displayable([2: "そんな気分にさせる woo!"], of: sheet) == [2: "そんな気分にさせる woo!"])
    }
}
