import Testing
@testable import Sonomi

/// キューを並べ替えて Sonos が番号（"Q:0/1"…）を振り直しても、行の目印が曲に付いて動くこと
struct QueueEntryTests {
    private func item(_ position: Int, _ uri: String) -> DIDLItem {
        var item = DIDLItem(id: "Q:0/\(position)")
        item.resURI = uri
        return item
    }

    @Test func followsTheSongAfterRenumbering() {
        let before = QueueEntry.entries([item(1, "a"), item(2, "b"), item(3, "c")])
        let after = QueueEntry.entries([item(1, "c"), item(2, "a"), item(3, "b")])
        #expect(after.map(\.id) == [before[2].id, before[0].id, before[1].id])
        #expect(after.map(\.index) == [0, 1, 2])
    }

    @Test func tellsTheSameSongApart() {
        #expect(Set(QueueEntry.entries([item(1, "a"), item(2, "a")]).map(\.id)).count == 2)
    }

    @Test(arguments: [PlayMode(), PlayMode(shuffle: true, repeatMode: .all), PlayMode(shuffle: true, repeatMode: .one)])
    func readsPlayModesFromTheLocalAPI(mode: PlayMode) {
        #expect(PlayMode(local: mode.localValue) == mode)
    }
}
