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

/// 曲の長押しメニューの「アルバムへ移動」
struct AlbumOfTrackTests {
    private func track(_ service: StreamingService, id: String, album: String? = "芽吹くとき - EP") -> CatalogTrack {
        CatalogTrack(service: service, serviceID: id, title: "芽吹くとき", artist: "yonige", album: album)
    }

    @Test func songWithAnIDOpensItsAlbum() {
        #expect(AppRoute.album(ofTrack: track(.appleMusic, id: "123"), isConnected: true)
                == .album(of: CatalogSong(service: .appleMusic, id: "123")))
        #expect(AppRoute.album(ofTrack: track(.spotify, id: "abc"), isConnected: true)
                == .album(of: CatalogSong(service: .spotify, id: "abc")))
        #expect(AppRoute.album(ofTrack: track(.spotify, id: "abc"), isConnected: false) == nil)
    }

    @Test func librarySongIsMatchedByName() {
        let song = CatalogTrack.appleMusic(id: "i.4YBNe8mIxGvL0gE", title: "芽吹くとき", artist: "yonige",
                                           album: "芽吹くとき - EP", duration: 219)
        #expect(AppRoute.album(ofTrack: song, isConnected: true) == .albumMatching(song))
        #expect(AppRoute.album(ofTrack: song, isConnected: false) == nil)
        #expect(AppRoute.album(ofTrack: track(.appleMusic, id: "", album: nil), isConnected: true) == nil)
    }

    @Test func matchedSongComesFromItsPage() {
        let match = TrackNameLocalizer.CatalogMatch(
            title: "芽吹くとき", artist: "yonige", album: "芽吹くとき - Single",
            songURL: URL(string: "https://music.apple.com/jp/album/a/1888137026?i=1888137027"))
        #expect(match.catalogSong == CatalogSong(service: .appleMusic, id: "1888137027"))
    }

    @Test func onlyServiceSongsInSonosListsHaveAnAlbum() {
        func item(_ uri: String) -> DIDLItem { DIDLItem(id: "1", title: "曲", album: "アルバム", resURI: uri) }
        #expect(CatalogTrack(item("x-sonos-http:song%3a123.mp4?sid=204&flags=8232&sn=3"))?.serviceID == "123")
        #expect(CatalogTrack(item("x-sonos-http:librarytrack%3ai.4YB.mp4?sid=204&flags=8232&sn=3"))?.serviceID == "")
        #expect(CatalogTrack(item("x-rincon-cpcontainer:1004206calbum%3a123?sid=204&flags=8300&sn=3")) == nil)
        #expect(CatalogTrack(item("x-file-cifs://nas/music/a.flac")) == nil)
        #expect(CatalogTrack(item("x-sonosapi-stream:s123?sid=254&flags=8224&sn=0")) == nil)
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

    /// iPad の広い画面ではライブラリの中身がサイドバーの項目になる。幅が変わっても、見ていたページを開いたままにする
    @Test func keepsThePageWhenTheWindowWidthChanges() throws {
        let album = AppRoute.album(of: CatalogSong(service: .appleMusic, id: "1"))
        let favorites = try #require(RootView.Section.favorites.route)
        let navigator = AppNavigator()
        navigator.section = .library
        navigator.paths[.library] = [favorites, album]

        navigator.adapt(isWide: true)
        #expect(navigator.section == .favorites)
        #expect(navigator.paths[.favorites] == [album])

        navigator.adapt(isWide: false)
        #expect(navigator.section == .library)
        #expect(navigator.paths[.library] == [favorites, album])

        // サイドバーに無いページは、最初の項目の上に積む
        navigator.paths[.library] = [album]
        navigator.adapt(isWide: true)
        #expect(navigator.section == .favorites)
        #expect(navigator.paths[.favorites] == [album])

        // ライブラリ以外のタブは、そのまま
        navigator.section = .home
        navigator.adapt(isWide: false)
        #expect(navigator.section == .home)
    }

    /// サイドバーのライブラリの項目。Apple Music は、つないでいて使えるときだけ
    @Test func sidebarShowsOnlyUsableLibraries() {
        typealias Section = RootView.Section
        #expect(Section.library(authorized: true, apiAvailable: true, spotify: false)
                == [.favorites, .sonosPlaylists, .appleRecent, .applePlaylists, .appleArtists, .appleAlbums, .appleSongs, .musicLibrary])
        #expect(Section.library(authorized: true, apiAvailable: false, spotify: false) == [.favorites, .sonosPlaylists, .musicLibrary])
        #expect(Section.library(authorized: false, apiAvailable: nil, spotify: false) == [.favorites, .sonosPlaylists, .connect, .musicLibrary])
        // Spotify は、つないでいるときだけ、Apple Music の下に並べる
        #expect(Section.library(authorized: true, apiAvailable: false, spotify: true)
                == [.favorites, .sonosPlaylists, .spotifyPlaylists, .spotifyAlbums, .musicLibrary])
    }

    /// アーティストの画面の「最新リリース」
    @Test func latestReleaseIsTheNewestDatedAlbum() {
        func album(_ id: String, _ date: String?) -> CatalogCollection {
            CatalogCollection(service: .appleMusic, kind: .album, serviceID: id, title: id, subtitle: "", releaseDate: date)
        }
        #expect([album("a", "2020-08-05"), album("b", "2026-10-08"), album("c", nil)].latestRelease?.serviceID == "b")
        #expect([album("c", nil)].latestRelease == nil)
    }

    /// アーティストの画面では、アルバムと「シングル＆EP」を分け、新しい順に並べる
    @Test func separatesSinglesFromAlbums() {
        func album(_ title: String, _ date: String?, detail: String? = nil) -> CatalogCollection {
            CatalogCollection(service: .appleMusic, kind: .album, serviceID: title, title: title, subtitle: "",
                              detail: detail, releaseDate: date)
        }
        #expect(!album("沈香学", nil).isSingleOrEP)
        #expect(album("あかねさす頃 - Single", nil).isSingleOrEP)
        #expect(album("朗らかな皮膚とて不服 - EP", nil).isSingleOrEP)
        // Spotify は題名ではなく種類で分かる
        #expect(album("Hello", nil, detail: "シングル · 2024年").isSingleOrEP)
        #expect([album("a", "2021-02-10"), album("b", nil), album("c", "2026-03-01")]
            .sorted(by: CatalogCollection.newestFirst).map(\.title) == ["c", "a", "b"])
    }
}
