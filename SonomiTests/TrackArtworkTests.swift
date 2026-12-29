import Foundation
import Testing
@testable import Sonomi

struct TrackArtworkTests {
    private func track(_ title: String, album: String?) -> CatalogTrack {
        CatalogTrack(service: .appleMusic, serviceID: "", title: title, artist: "A", album: album)
    }

    /// 表紙のないプレイリストは、初めの 4 枚のアルバムを並べる
    @Test func picksOneTrackFromEachOfTheFirstFourAlbums() {
        let tracks = [track("1", album: "a"), track("2", album: "a"), track("3", album: "b"),
                      track("4", album: "c"), track("5", album: "d"), track("6", album: "e")]
        #expect(TrackArtwork.coverTracks(of: tracks).map(\.title) == ["1", "3", "4", "5"])
    }

    /// 4 枚に満たなければ、初めの 1 曲のジャケットだけを使う
    @Test func usesTheFirstTrackWhenThereAreFewerAlbums() {
        #expect(TrackArtwork.coverTracks(of: [track("1", album: "a"), track("2", album: "b")]).map(\.title) == ["1"])
        #expect(TrackArtwork.coverTracks(of: []).isEmpty)
    }

    /// Web の画像は、確かめずにそのまま使う
    @Test func keepsWebArtwork() async {
        var song = track("1", album: "a")
        song.artworkURL = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/b.jpg/600x600bb.jpg")
        #expect(await TrackArtwork.url(for: song) == song.artworkURL)
    }
}
