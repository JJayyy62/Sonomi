import Foundation
import SwiftUI
import Testing
@testable import Sonomi

struct CatalogSongTests {
    private let spotifyID = "4uLU6hMCjMI75M1A2tKUQC"
    private let page = URL(string: "https://music.apple.com/jp/album/amore/6781591897?i=6781591910")!

    @Test func catalogSongUsesTheIDInTheURI() {
        let song = CatalogSong(uri: "x-sonosapi-hls-static:song%3a123?sid=204&flags=8232&sn=3", liveObjectID: nil,
                               catalogURL: page)
        #expect(song == CatalogSong(service: .appleMusic, id: "123"))
    }

    /// 自分のライブラリの曲は、カタログで照合したページから曲の ID を取る
    @Test func librarySongUsesTheMatchedPage() {
        let uri = "x-sonos-http:librarytrack%3ai.4YBNe8mIxGvL0gE.mp4?sid=204&flags=8232&sn=3"
        #expect(CatalogSong(uri: uri, liveObjectID: nil, catalogURL: page)
                == CatalogSong(service: .appleMusic, id: "6781591910"))
        #expect(CatalogSong(uri: uri, liveObjectID: nil) == nil)
    }

    @Test func spotifyConnectUsesTheLiveID() {
        let uri = "x-sonos-vli:RINCON_1:2,spotify:0123456789abcdef"
        #expect(CatalogSong(uri: uri, liveObjectID: "spotify:track:\(spotifyID)", catalogURL: page)
                == CatalogSong(service: .spotify, id: spotifyID))
        #expect(CatalogSong(uri: uri, liveObjectID: nil, catalogURL: page) == nil)
    }
}

struct AlbumArtistRouteTests {
    @Test func opensTheArtistOfACatalogAlbum() {
        #expect(AppRoute.artist(ofAlbum: "123", by: "ReoNa", service: .appleMusic)
                == .albumArtist(service: .appleMusic, albumID: "123"))
    }

    /// コンピレーションと、自分のライブラリにだけあるアルバムにはアーティストのページがない
    @Test func someAlbumsHaveNoArtistPage() {
        #expect(AppRoute.artist(ofAlbum: "123", by: "Various Artists", service: .appleMusic) == nil)
        #expect(AppRoute.artist(ofAlbum: "l.abc", by: "ReoNa", service: .appleMusic) == nil)
    }
}

@MainActor
struct AppNavigatorTests {
    /// 再生画面を閉じ、今のタブだけにページを積む
    @Test func opensThePageInTheCurrentTab() {
        let navigator = AppNavigator()
        navigator.section = .library
        navigator.showNowPlaying = true
        navigator.open(.album(of: CatalogSong(service: .appleMusic, id: "1")))
        #expect(!navigator.showNowPlaying)
        #expect(navigator.paths[.library]?.count == 1)
        #expect(navigator.paths[.home] == nil)
    }
}
