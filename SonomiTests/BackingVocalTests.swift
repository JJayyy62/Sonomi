import Testing
@testable import Sonomi

/// バックコーラスも、メイン歌詞と同じように歌に合わせて塗り終わること
struct BackingVocalTests {
    private func line(_ id: Int, _ start: Double, _ end: Double, backing: (Double, Double)? = nil) -> LyricLine {
        LyricLine(id: id, time: start, text: "main", endTime: max(end, backing?.1 ?? end),
                  words: [LyricWord(start: start, end: end, text: "main")],
                  background: backing.map { [LyricWord(start: $0.0, end: $0.1, text: "(ooh)")] } ?? [],
                  backgroundText: backing == nil ? "" : "(ooh)")
    }

    private func isActive(_ index: Int, in lines: [LyricLine], at time: Double) -> Bool {
        LyricLine.focus(in: lines, at: time, anchorSwitchTimes: LyricLine.anchorSwitchTimes(in: lines)).active.contains(index)
    }

    /// 次の行へ移るころに始まるバックコーラスは、歌い終わるまで行を強調したままにする
    @Test func keepsLineUntilLateBackingEnds() {
        let lines = [line(0, 10, 12, backing: (12.6, 13.2)), line(1, 13, 16), line(2, 17, 19)]
        #expect(LyricLine.heldUntil(0, in: lines) == 13.2)
        #expect(isActive(0, in: lines, at: 13.1))
        #expect(isActive(1, in: lines, at: 13.1))
        #expect(!isActive(0, in: lines, at: 13.3))
    }

    /// メイン歌詞と同じ 1.5 倍までの速さで塗り終えられるなら、これまでどおり次の行へ移る
    @Test func movesOnWhenBackingCanFinishInTime() {
        let lines = [line(0, 10, 11, backing: (11, 12.7)), line(1, 13, 16)]
        #expect(LyricLine.heldUntil(0, in: lines) == nil)
    }

    /// さらに次の行へ移るときは一緒に送られるので、それまでに塗り終える
    @Test func finishesBeforeThirdLine() {
        let lines = [line(0, 10, 12, backing: (12.6, 15)), line(1, 13, 14), line(2, 14.5, 16)]
        #expect(LyricLine.heldUntil(0, in: lines) == 14)
        #expect(isActive(0, in: lines, at: 13.9))
    }

    /// バックコーラスが無い行と、次の行と重なるメイン歌詞の扱いは変えない
    @Test func leavesMainVocalsAlone() {
        #expect(LyricLine.heldUntil(0, in: [line(0, 10, 13.2), line(1, 13, 16)]) == nil)
        #expect(LyricLine.heldUntil(0, in: [line(0, 10, 13.6), line(1, 13, 16), line(2, 13.8, 18)]) == 13.6)
    }
}
