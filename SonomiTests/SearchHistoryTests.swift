import Foundation
import Testing
@testable import Sonomi

/// 検索から再生した曲と、開いたアーティスト・アルバムの履歴
@MainActor
struct SearchHistoryTests {
    private let defaults: UserDefaults
    private let history: SearchHistory

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "SearchHistoryTests-\(UUID().uuidString)"))
        history = SearchHistory(defaults: defaults)
    }

    private func song(_ id: String, title: String = "曲", service: StreamingService = .appleMusic) -> SearchHistory.Item {
        .song(CatalogTrack(service: service, serviceID: id, title: title, artist: "人", album: "盤",
                           artworkURL: URL(string: "https://example.com/\(id).jpg"), duration: 200, explicit: true))
    }

    private func artist(_ id: String) -> SearchHistory.Item {
        .artist(CatalogArtist(service: .appleMusic, serviceID: id, name: "人\(id)"))
    }

    private func album(_ id: String) -> SearchHistory.Item {
        .album(CatalogCollection(service: .appleMusic, kind: .album, serviceID: id, title: "盤", subtitle: "人",
                                 artworkURL: URL(string: "https://example.com/a.jpg"), detail: "2024"))
    }

    private func library(_ id: String) -> SearchHistory.Item {
        .library(DIDLItem(id: id, title: "自分の曲", creator: "人", resURI: "x-file-cifs://nas/\(id).flac"))
    }

    @Test func newestComesFirst() {
        history.add(song("1"))
        history.add(artist("2"))
        #expect(history.items == [artist("2"), song("1")])
    }

    @Test func playingAgainMovesTheSongToTheTop() {
        history.add(song("1", title: "古い名前"))
        history.add(song("2"))
        history.add(song("1", title: "新しい名前"))
        #expect(history.items == [song("1", title: "新しい名前"), song("2")])
    }

    @Test func sameNumberFromAnotherKindOrServiceIsKeptApart() {
        history.add(song("1"))
        history.add(artist("1"))
        history.add(album("1"))
        history.add(song("1", service: .spotify))
        history.add(library("1"))
        #expect(history.items.count == 5)
    }

    @Test func keepsOnlyTheLatestTwenty() {
        for number in 1...21 { history.add(song("\(number)")) }
        #expect(history.items.count == 20)
        #expect(history.items.first == song("21"))
        #expect(history.items.last == song("2"))
    }

    @Test func removesOneItem() {
        history.add(song("1"))
        history.add(song("2"))
        history.remove(song("1"))
        #expect(history.items == [song("2")])
        #expect(SearchHistory(defaults: defaults).items == [song("2")])
    }

    @Test func clearsEverything() {
        history.add(song("1"))
        history.clear()
        #expect(history.items.isEmpty)
        #expect(SearchHistory(defaults: defaults).items.isEmpty)
    }

    @Test func everyKindSurvivesRelaunch() {
        let all = [library("a"), album("3"), artist("2"), song("1")]
        for item in all.reversed() { history.add(item) }
        #expect(SearchHistory(defaults: defaults).items == all)
    }
}
