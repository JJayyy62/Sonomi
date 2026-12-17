import Foundation
import Testing
@testable import Sonomi

struct LyricSheetTests {
    private func line(_ id: Int, _ text: String, at time: Double = 0, end: Double? = nil, backing: String = "",
                      side: LyricLine.Side = .leading) -> LyricLine {
        LyricLine(id: id, time: time, text: text, endTime: end, backgroundText: backing, side: side)
    }

    @Test func keepsLineIDsAndSkipsInterludesAndBackingOnlyLines() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            line(0, ""), line(1, "one"), line(2, "", backing: "(ooh)"), line(3, "two", backing: "(two)"),
        ])
        #expect(sheet.lines.map(\.id) == [1, 3])
        #expect(sheet.lines[1].backing == "(two)")
    }

    @Test func findsStanzasFromInterludesAndGaps() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: [
            line(0, "a", at: 0, end: 2), line(1, "b", at: 2.2, end: 4), line(2, "c", at: 7, end: 9),
            line(3, "", at: 9), line(4, "d", at: 20),
        ])
        #expect(sheet.lines.map(\.startsStanza) == [true, false, true, true])
    }

    @Test func reusesTranslationsOnlyWhereTheNeighboursAlsoMatch() {
        let chorus = ["x", "y", "z"]
        let texts = ["intro"] + chorus + ["verse"] + chorus + ["outro"]
        let sheet = LyricSheet(title: "", artist: "", lyrics: texts.enumerated().map { line($0.offset, $0.element) })
        // サビの真ん中の行だけが、前後まで同じ
        #expect(sheet.lines.map(\.repeatOf) == [nil, nil, nil, nil, nil, nil, 2, nil, nil])
        #expect(sheet.fillingRepeats([2: "Y"])[6] == "Y")
    }

    @Test func repeatsPointAtALineThatIsTranslated() {
        let sheet = LyricSheet(title: "", artist: "", lyrics: (0..<6).map { line($0, "Same  line") })
        let translated = Set(sheet.linesToTranslate.map(\.id))
        #expect(sheet.lines.compactMap(\.repeatOf).allSatisfy(translated.contains))
        #expect(sheet.lines.filter { $0.repeatOf != nil }.count == 3)
    }

    @Test func fingerprintChangesWithTextAndNumbering() {
        func fingerprint(_ lines: [LyricLine]) -> String {
            LyricSheet(title: "t", artist: "a", lyrics: lines).fingerprint
        }
        let base = fingerprint([line(1, "a"), line(2, "b")])
        #expect(base == fingerprint([line(1, "a"), line(2, "b")]))
        #expect(base != fingerprint([line(1, "a"), line(3, "b")]))
        #expect(base != fingerprint([line(1, "a"), line(2, "c")]))
    }

    /// TTML（lrc.red の形式）から作った行でも、番号・歌い手・バックコーラスが崩れない
    @Test func worksWithParsedTTML() {
        let xml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><head><metadata>
        <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/></metadata></head>
        <body><div>
        <p begin="10" end="12" ttm:agent="v1"><span begin="10" end="11">Hello</span> <span begin="11" end="12">there</span></p>
        <p begin="12" end="14" ttm:agent="v2"><span begin="12" end="13">Hi</span> <span ttm:role="x-bg"><span begin="13" end="14">(hey)</span></span></p>
        </div></body></tt>
        """
        let lines = TTMLParser.parse(xml)
        let sheet = LyricSheet(title: "", artist: "", lyrics: lines)
        // 前奏の「•••」が 0 番に入る
        #expect(lines.first?.isInterlude == true)
        #expect(sheet.lines.map(\.id) == [1, 2])
        #expect(sheet.lines.map(\.text) == ["Hello there", "Hi"])
        #expect(sheet.lines.map(\.isSecondVoice) == [false, true])
        #expect(sheet.lines[1].backing == "(hey)")
    }
}
