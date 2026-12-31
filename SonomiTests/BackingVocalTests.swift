import Testing
@testable import Sonomi

/// 2 行にわたる表示はメイン歌詞だけで決め、バックコーラスは行が送られた後も最後まで塗ること
struct BackingVocalTests {
    private func line(_ id: Int, _ start: Double, _ end: Double, backing: (Double, Double)? = nil) -> LyricLine {
        LyricLine(id: id, time: start, text: "main", endTime: max(end, backing?.1 ?? end),
                  words: [LyricWord(start: start, end: end, text: "main")],
                  background: backing.map { [LyricWord(start: $0.0, end: $0.1, text: "(ooh)")] } ?? [],
                  backgroundText: backing == nil ? "" : "(ooh)")
    }

    private func active(in lines: [LyricLine], at time: Double) -> Set<Int> {
        LyricLine.focus(in: lines, at: time, anchorSwitchTimes: LyricLine.anchorSwitchTimes(in: lines)).active
    }

    // MARK: 2 行にわたる表示

    /// バックコーラスだけが次の行と重なるときは、2 行にしない
    @Test func backingAloneDoesNotShowTwoLines() {
        let lines = [line(0, 10, 12, backing: (12.6, 15)), line(1, 13, 16), line(2, 17, 19)]
        #expect(LyricLine.heldUntil(0, in: lines) == nil)
        #expect(active(in: lines, at: 12.4) == [0])
        #expect(active(in: lines, at: 12.6) == [1])
    }

    /// メイン歌詞どうしが重なるときは 2 行にし、メイン歌詞の歌い終わりで終える（バックコーラスで延ばさない）
    @Test func mainVocalsDecideWhenTwoLinesEnd() {
        let lines = [line(0, 10, 13.6, backing: (13, 16)), line(1, 13, 17), line(2, 18, 19)]
        #expect(LyricLine.heldUntil(0, in: lines) == 13.6)
        #expect(active(in: lines, at: 13.5) == [0, 1])
        #expect(active(in: lines, at: 13.7) == [1])
    }

    /// 単語の時刻が無い行の終わりには、バックコーラスの分が入っていることがある
    @Test func untimedMainVocalsDoNotCountBacking() {
        var first = line(0, 10, 12, backing: (12.6, 15))
        first.words = []
        #expect(LyricLine.heldUntil(0, in: [first, line(1, 13, 16)]) == nil)
        // バックコーラスだけの行
        let only = LyricLine(id: 0, time: 10, text: "", endTime: 15,
                             background: [LyricWord(start: 10, end: 15, text: "(ooh)")], backgroundText: "(ooh)")
        #expect(LyricLine.heldUntil(0, in: [only, line(1, 13, 16)]) == nil)
    }

    /// バックコーラスが無い行の扱いは変えない
    @Test func leavesMainVocalsAlone() {
        #expect(LyricLine.heldUntil(0, in: [line(0, 10, 13.2), line(1, 13, 16)]) == nil)
        #expect(LyricLine.heldUntil(0, in: [line(0, 10, 13.6), line(1, 13, 16), line(2, 13.8, 18)]) == 13.6)
        var untimed = line(0, 10, 13.6)
        untimed.words = []
        #expect(LyricLine.heldUntil(0, in: [untimed, line(1, 13, 16)]) == 13.6)
    }

    // MARK: 塗り

    /// 行が送られた後も、バックコーラスは歌い終わるまで光らせておく
    @Test func backingKeepsShiningAfterTheLineMovesOn() {
        let lines = [line(0, 10, 12, backing: (12.6, 15)), line(1, 13, 16), line(2, 17, 19)]
        #expect(!active(in: lines, at: 14).contains(0))
        #expect(lines[0].isSingingBacking(at: 14))
        #expect(!lines[0].isSingingBacking(at: 15.1))
        #expect(!line(0, 10, 12).isSingingBacking(at: 11))
    }

    /// 行が送られるかどうかに関係なく、速めずに歌のとおりに塗る
    @Test func backingFillsAtTheSungSpeed() {
        let sung = line(0, 10, 12, backing: (12.6, 15))
        for time in [11, 12.7, 14, 14.9] {
            #expect(KaraokeRenderer.backingClock(for: sung, isActive: time < 12.5, at: time)
                    == KaraokeRenderer.Clock(time: time, liftDeadline: nil))
        }
        // 塗り終えた後は、浮き上がりが落ち着くまで動かしてから、描き直しをやめる
        #expect(KaraokeRenderer.backingClock(for: sung, isActive: false, at: 15.3) != nil)
        #expect(KaraokeRenderer.backingClock(for: sung, isActive: false, at: 16) == nil)
        #expect(KaraokeRenderer.backingClock(for: line(0, 10, 12), isActive: false, at: 11) == nil)
    }
}
