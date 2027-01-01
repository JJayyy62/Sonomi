import Foundation
import Testing
@testable import Sonomi

/// 行の時刻を文字数で割っただけの「単語単位」の歌詞は、行単位の歌詞として扱う
struct EvenlySplitWordsTests {
    /// 1 行の時刻を、文字数で均等に割った単語（1 ミリ秒の丸めも、実物と同じように入れる）
    private func evenWords(_ pieces: [String], from start: Double, unit: Double,
                           weight: (String) -> Int = { $0.count }) -> [LyricWord] {
        var time = start
        return pieces.map { piece in
            let end = time + unit * Double(weight(piece))
            defer { time = end }
            return LyricWord(start: (time * 1000).rounded() / 1000, end: (end * 1000).rounded() / 1000, text: piece)
        }
    }

    /// 実際に歌った長さの単語
    private func sungWords(_ pieces: [String], from start: Double) -> [LyricWord] {
        let lengths = [0.21, 0.34, 0.18, 0.52, 0.27]
        var time = start
        return pieces.enumerated().map { index, piece in
            let end = time + lengths[index % lengths.count]
            defer { time = end }
            return LyricWord(start: time, end: end, text: piece)
        }
    }

    private func line(_ index: Int, _ words: [LyricWord], background: [LyricWord] = []) -> LyricLine {
        LyricLine(id: index, time: Double(index) * 5, text: words.map(\.text).joined(),
                  endTime: max(words.last?.end ?? 0, background.last?.end ?? 0), words: words,
                  background: background, backgroundText: background.map(\.text).joined())
    }

    private func song(_ count: Int = 8, _ words: (Int) -> [LyricWord]) -> [LyricLine] {
        LyricLine.finalize((0..<count).map { line($0, words($0)) })
    }

    private let phrase = ["君", "を", "泣", "か", "す", "か", "ら ", "だ", "か", "ら"]

    /// 実例：「芽吹くとき」は、どの文字も同じ長さ
    @Test func wordsSplitEvenlyByCharacterBecomeLineTimed() {
        let lines = song { evenWords(["君", "を", "思い", "出", "す"], from: Double($0) * 5, unit: 0.1987) }
        #expect(lines.allSatisfy { !$0.isWordSynced })
        #expect(lines.map(\.text) == Array(repeating: "君を思い出す", count: 8))
        #expect(lines.map(\.time) == (0..<8).map { Double($0) * 5 })
    }

    /// 実例：「晩餐歌（弾き語りver）」は、空白も 1 文字に数えて割ってある
    @Test func aSpaceMayCountAsACharacter() {
        #expect(song { evenWords(phrase, from: Double($0) * 5, unit: 0.199) }.allSatisfy { !$0.isWordSynced })
    }

    @Test func aSpaceMayNotCountAsACharacter() {
        let lines = song {
            evenWords(phrase, from: Double($0) * 5, unit: 0.199) { $0.filter { !$0.isWhitespace }.count }
        }
        #expect(lines.allSatisfy { !$0.isWordSynced })
    }

    @Test func wordsMayAllHaveTheSameLength() {
        let lines = song { evenWords(["Every ", "little ", "thing ", "is"], from: Double($0) * 5, unit: 0.3) { _ in 1 } }
        #expect(lines.allSatisfy { !$0.isWordSynced })
    }

    @Test func reallySungWordsAreKept() {
        #expect(song { sungWords(phrase, from: Double($0) * 5) }.allSatisfy { $0.isWordSynced })
    }

    /// 本物の歌詞にも、たまたま同じ長さの続く行はある（ラップなど。調べた曲では多くて 7%）
    @Test func aFewEvenLinesDoNotMakeTheSongFake() {
        let lines = song { index in
            index < 2 ? evenWords(phrase, from: Double(index) * 5, unit: 0.2) : sungWords(phrase, from: Double(index) * 5)
        }
        #expect(lines.allSatisfy { $0.isWordSynced })
    }

    /// 2 語以下の行は、同じ長さになりやすく手がかりにならない
    @Test func shortLinesAreNotEvidence() {
        #expect(song { evenWords(["Oh ", "yeah"], from: Double($0) * 5, unit: 0.3) { _ in 1 } }.allSatisfy { $0.isWordSynced })
    }

    @Test func backingVocalsBecomeLineTimedToo() {
        let lines = LyricLine.finalize((0..<8).map { index in
            let start = Double(index) * 5
            return line(index, evenWords(phrase, from: start, unit: 0.2),
                        background: evenWords(["(ah ", "ah ", "ah)"], from: start + 3, unit: 0.9))
        })
        #expect(lines.allSatisfy { $0.background.isEmpty && $0.backgroundText == "(ah ah ah)" })
        // 行の終わりは本編の終わり。バックコーラスが次の行に重なっても 2 行にしない
        #expect(abs((lines[0].vocalEnd ?? 0) - 2.2) < 0.01)
        #expect(lines.indices.allSatisfy { LyricLine.heldUntil($0, in: lines) == nil })
    }

    /// LiriQo の Apple Music も、均等に割っただけなら単語単位とはみなさず、LyricsDB の行単位の歌詞を使う
    @Test func evenlySplitAppleMusicDoesNotOutrankLyricsDB() {
        let database = song { evenWords(phrase, from: Double($0) * 5, unit: 0.199) }
        let timed = (0..<8).map { index in
            let words = evenWords(phrase, from: Double(index) * 5, unit: 0.199)
            return LiriQoClient.TimedLine(
                text: phrase.joined(), start: Double(index) * 5000, end: (words.last?.end ?? 0) * 1000,
                words: words.map { .init(text: $0.text.trimmingCharacters(in: .whitespaces), start: $0.start * 1000,
                                         end: $0.end * 1000) },
                agent: nil, isInstrumental: false)
        }
        let apple = LiriQoClient.Track(provider: LiriQoClient.appleMusic, upstreamProvider: nil, syncLevel: "word",
                                       duration: nil, plain: nil, timed: timed)
        #expect(LiriQoClient.select(lyricsDB: database, lrcRed: nil, tracks: [apple], duration: 0)?.1 == .lyricsDB)
    }

    // MARK: 行の短い曲

    /// 行の長さ（秒）を並べて、どの行も 10 文字で均等に割った TTML を作る
    private func ttml(_ lengths: [Double], trailing: [String] = []) -> String {
        let syllables = ["君", "を", "泣", "か", "す", "か", "ら", "だ", "か", "ら"] + trailing
        var start = 1.0
        let lines = lengths.map { length in
            let words = evenWords(syllables, from: start, unit: length / 10)
            defer { start += length + 0.5 }
            let spans = words.map { #"<span begin="\#($0.start)" end="\#($0.end)">\#($0.text)</span>"# }.joined()
            return #"<p begin="\#(start)" end="\#(start + length)">\#(spans)</p>"#
        }
        return #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div>\#(lines.joined())</div></body></tt>"#
    }

    private func lyricsDB(_ lengths: [Double], trailing: [String] = []) -> [LyricLine] {
        guard case .synced(let lines) = LyricsDBClient.state(fromTTML: ttml(lengths, trailing: trailing)) else { return [] }
        return lines
    }

    /// 実例：「where 2人」。行が短ければ、均等に割った時刻でも歌い方と大きくは違わない
    @Test func lyricsDBKeepsEvenWordsWhenLinesAreShort() {
        let lines = lyricsDB(Array(repeating: 2.4, count: 8))
        #expect(lines.count == 8)
        #expect(lines.allSatisfy { $0.words.count == 10 })
    }

    /// 実例：「where 2人」は、どの行の終わりにも空白だけの単語がある。歌っていないので、行の長さに数えない
    @Test func aTrailingSpaceDoesNotMakeALineLonger() {
        let lines = lyricsDB(Array(repeating: 2.4, count: 8), trailing: [" "])
        #expect(lines.count == 8)
        #expect(lines.allSatisfy { $0.isWordSynced })
    }

    /// 実例：「芽吹くとき」
    @Test func lyricsDBDropsEvenWordsWhenLinesAreLong() {
        let lines = lyricsDB(Array(repeating: 2.6, count: 8))
        #expect(lines.count == 8)
        #expect(lines.allSatisfy { !$0.isWordSynced })
    }

    /// 実例：「サクラキミワタシ」。短い行が多くても、長い行が混ざっていればずれが目立つ（ただの平均は 2.5 秒）
    @Test func longLinesAmongShortOnesCountMore() {
        let lines = lyricsDB([1.5, 1.5, 1.5, 1.5, 1.5, 1.5, 5.5, 5.5])
        #expect(lines.count == 8)
        #expect(lines.allSatisfy { !$0.isWordSynced })
    }

    /// 確かめたのは LyricsDB の歌詞だけなので、ほかの取得元では行が短くても行単位にする
    @Test func otherSourcesDropEvenWordsEvenWhenLinesAreShort() {
        let lines = TTMLParser.parse(ttml(Array(repeating: 1.5, count: 8)))
        #expect(lines.count == 8)
        #expect(lines.allSatisfy { !$0.isWordSynced })
    }
}
