import Foundation
import Testing
@testable import Sonomi

/// 偽のスピーカーのキュー。再生中の曲の前へ別の曲を動かしたとき、再生位置が曲に付いて動くもの（`followsSong`）と、
/// 番号のまま動かないものの両方で確かめる（Sonos の公開資料に書かれていないため）
@MainActor
private final class FakeQueue {
    var songs: [String]
    var current = 0
    var played: [String] = []
    let followsSong: Bool

    init(_ songs: [String], followsSong: Bool = true) {
        self.songs = songs
        self.followsSong = followsSong
    }

    func move(_ from: Int, _ to: Int) {
        let playing = songs[current]
        songs.insert(songs.remove(at: from), at: to)
        if followsSong { current = songs.firstIndex(of: playing)! }
    }

    func seek(_ index: Int) { current = index }
    func play() { played.append(songs[current]) }
}

@MainActor
struct QueueShuffleTests {
    private let songs = ["1", "2", "3", "4", "5"]

    @Test(arguments: [true, false], 0..<5)
    func startsFromThePickedSong(followsSong: Bool, first: Int) async throws {
        let queue = FakeQueue(songs, followsSong: followsSong)
        try await QueueShuffle.start(first: first, move: queue.move, seek: queue.seek, play: queue.play)
        #expect(queue.played == [songs[first]])
        #expect(queue.songs.first == songs[first])
        #expect(queue.current == 0)
    }

    // MARK: 曲順

    @Test func keepsPlayedSongsWhenShuffling() {
        let order = QueueShuffle.shuffled(count: 50, keeping: 10)
        #expect(Array(order.prefix(10)) == Array(0..<10))
        #expect(order.sorted() == Array(0..<50))
        #expect(QueueShuffle.shuffled(count: 1, keeping: 3) == [0])
        #expect(QueueShuffle.shuffled(count: 0, keeping: 1).isEmpty)
    }

    /// 4 から始めたシャッフルを解除したら、1 ではなく 5 に続く
    @Test func continuesAfterTheCurrentSongWhenTurnedOff() {
        let queue = ["4", "2", "5", "1", "3"]
        let order = QueueShuffle.unshuffled(queue, original: songs, keeping: 1)
        #expect(order.map { queue[$0] } == ["4", "5", "1", "2", "3"])
    }

    @Test func restoresTheWholeOrderWhenNothingIsPlaying() {
        let queue = ["4", "2", "5", "1", "3"]
        let order = QueueShuffle.unshuffled(queue, original: songs, keeping: 0)
        #expect(order.map { queue[$0] } == songs)
    }

    @Test func handlesTheSameSongTwice() {
        let queue = ["b", "a", "c", "a"]
        let order = QueueShuffle.unshuffled(queue, original: ["a", "b", "a", "c"], keeping: 1)
        #expect(order.sorted() == [0, 1, 2, 3])
        #expect(order.map { queue[$0] } == ["b", "a", "c", "a"])
    }

    // MARK: 記録

    @Test func keepsTheRecordWhenOneSongIsRemoved() {
        #expect(QueueShuffle.reconciled(original: songs, with: ["4", "2", "5", "1"]) == ["1", "2", "4", "5"])
    }

    @Test func addsNewSongsToTheRecord() {
        #expect(QueueShuffle.reconciled(original: ["1", "2"], with: ["2", "x", "1", "1"]) == ["1", "2", "x", "1"])
    }

    @Test(arguments: [[], ["x", "y"], ["1", "x"], ["1", "2"]])
    func forgetsTheRecordOfAnotherQueue(uris: [String]) {
        #expect(QueueShuffle.reconciled(original: songs, with: uris) == nil)
    }

    // MARK: 並べ替え

    @Test func reordersOnTheSpeaker() async throws {
        let queue = FakeQueue(songs)
        let done = try await QueueReorder(order: [0, 3, 1, 4, 2])
            .run(isCancelled: { false }, move: queue.move, play: { _ in })
        #expect(done)
        #expect(queue.songs == ["1", "4", "2", "5", "3"])
        #expect(queue.current == 0)
    }

    @Test func stopsWhenCancelled() async throws {
        let queue = FakeQueue(songs)
        var moves = 0
        let done = try await QueueReorder(order: [4, 3, 2, 1, 0])
            .run(isCancelled: { moves == 2 }, move: { moves += 1; queue.move($0, $1) }, play: { _ in })
        #expect(!done)
        #expect(moves == 2)
    }

    /// 並べ替えの途中で押した曲は、そのとき Sonos にある位置へ読み替えて再生する
    @Test func playsTheTappedSongWhileReordering() async throws {
        let queue = FakeQueue(songs)
        let order = [4, 3, 2, 1, 0]
        let reorder = QueueReorder(order: order)
        var moves = 0
        _ = try await reorder.run(isCancelled: { false }, move: {
            queue.move($0, $1)
            moves += 1
            if moves == 1 { #expect(reorder.jump(to: 3)) }
        }, play: { queue.seek($0); queue.play() })
        #expect(queue.played == [songs[order[3]]])
        #expect(queue.songs == order.map { songs[$0] })
        #expect(!reorder.jump(to: 0))
    }
}
