import Foundation
import Testing
@testable import Sonomi

/// 検索結果の絞り込みと、「上位の検索結果」の並び
struct SearchHitsTests {
    private func song(_ title: String) -> CatalogTrack {
        CatalogTrack(service: .appleMusic, serviceID: title, title: title, artist: "A")
    }
    private func album(_ title: String) -> CatalogCollection {
        CatalogCollection(service: .appleMusic, kind: .album, serviceID: title, title: title, subtitle: "A")
    }
    private func artist(_ name: String) -> CatalogArtist {
        CatalogArtist(service: .appleMusic, serviceID: name, name: name, artworkURL: nil)
    }

    @Test func filtersByKind() {
        let hits = SearchHits(CatalogSearchResults(tracks: [song("s1"), song("s2")], albums: [album("a1")],
                                                   playlists: [], artists: [artist("p1")]), term: "x")
        #expect(hits.list(.songs).map(\.title) == ["s1", "s2"])
        #expect(hits.list(.albums).map(\.title) == ["a1"])
        #expect(hits.list(.artists).map(\.title) == ["p1"])
        #expect(hits.list(.playlists).isEmpty)
        // 上位の検索結果には、どの種類も入る
        #expect(Set(hits.list(.top).map(\.kind)) == [.songs, .albums, .artists])
        #expect(!hits.isEmpty)
        #expect(SearchHits().isEmpty)
    }

    /// 曲名で探したら曲、アーティスト名で探したらアーティストが先頭に来る
    @Test func topResultsStartWithTheNamedItem() {
        let results = CatalogSearchResults(tracks: [song("Golden"), song("Golden (Remix)"), song("Other")],
                                           albums: [album("KPop")], playlists: [], artists: [artist("HUNTR/X"), artist("YOASOBI")])
        #expect(SearchHits(results, term: "golden").list(.top).first?.title == "Golden")
        #expect(SearchHits(results, term: " yoasobi ").list(.top).first?.title == "YOASOBI")
        #expect(SearchHits(results, term: "ｋｐｏｐ").list(.top).first?.title == "KPop")
    }

    /// 曲ばかりにならないよう種類を混ぜ、同じものは 2 度出さない
    @Test func topResultsMixKindsWithoutRepeating() {
        let results = CatalogSearchResults(tracks: (1...30).map { song("s\($0)") }, albums: (1...3).map { album("a\($0)") },
                                           playlists: [], artists: (1...3).map { artist("p\($0)") })
        let top = SearchHits(results, term: "p2").list(.top)
        #expect(top.map(\.title).prefix(5) == ["p2", "s1", "s2", "p1", "a1"])
        #expect(top.count == 20)
        #expect(Set(top.map(\.id)).count == top.count)
    }

    /// サービスにない種類には切り替えられない
    @Test func playlistsAreNotOfferedForTheMusicLibrary() {
        #expect(SearchHits.Kind.filters(for: nil) == [.top, .artists, .albums, .songs])
        #expect(SearchHits.Kind.filters(for: .appleMusic) == [.top, .artists, .albums, .songs, .playlists])
    }
}
