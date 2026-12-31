import Testing
@testable import Sonomi

/// 再生画面のルーム名の長押しで、次のルームに切り替えること
struct RoomSwitchTests {
    private func group(_ name: String) -> SonosGroup {
        let speaker = SonosSpeaker(uuid: name, roomName: name, host: "192.0.2.1")
        return SonosGroup(id: name, coordinator: speaker, members: [speaker])
    }

    @Test func goesThroughRoomsByNameAndBackToTheFirst() {
        let rooms = [group("C"), group("A"), group("B")]
        #expect(SonosGroup.next(after: group("A"), in: rooms)?.id == "B")
        #expect(SonosGroup.next(after: group("B"), in: rooms)?.id == "C")
        #expect(SonosGroup.next(after: group("C"), in: rooms)?.id == "A")
    }

    @Test func hasNowhereToGoWithOneRoom() {
        #expect(SonosGroup.next(after: group("A"), in: [group("A")]) == nil)
        #expect(SonosGroup.next(after: nil, in: [group("A"), group("B")]) == nil)
        #expect(SonosGroup.next(after: group("X"), in: [group("A"), group("B")]) == nil)
    }

    /// 短く押したときは、これまでどおりスピーカーの画面を開く
    @Test func aShortPressOpensTheList() {
        var hold = RoomHold()
        hold.press()
        #expect(hold.isHolding)
        hold.release()
        #expect(!hold.isHolding)
        #expect(hold.shouldOpenList())
    }

    /// 切り替えた後に指を離しても、スピーカーの画面は開かない。次に押したときは、また開ける
    @Test func releasingAfterTheSwitchDoesNotOpenTheList() {
        var hold = RoomHold()
        hold.press()
        hold.finish()
        #expect(!hold.isHolding)
        hold.release()
        #expect(!hold.shouldOpenList())
        hold.press()
        hold.release()
        #expect(hold.shouldOpenList())
    }

    /// 離した後に遅れて時間が来ても、切り替えたことにしない
    @Test func finishingAfterReleaseDoesNothing() {
        var hold = RoomHold()
        hold.press()
        hold.release()
        let switched = hold.finish()
        #expect(!switched)
        #expect(hold.shouldOpenList())
    }
}
