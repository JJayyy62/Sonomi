import Foundation
import Testing
@testable import Sonomi

/// 共有メニューのショートカット「Sonomiで開く」から届くリンク
@MainActor
struct OpenLinkTests {
    /// ショートカットと同じく、共有されたリンクを丸ごと符号化して渡す
    private func opened(_ link: String) -> URL {
        URL(string: "sonomi://open?link=" + link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)!
    }

    @Test func opensThePageOfWhatWasShared() {
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/album/name/12"))
                == .linked(.album(.appleMusic, id: "12", title: "Apple Music")))
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/playlist/%E5%90%8D%E5%89%8D/pl.u-9?ls=1"))
                == .linked(.playlist(.appleMusic, id: "pl.u-9", title: "Apple Music")))
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/artist/%E5%90%8D%E5%89%8D/34"))
                == .linkedArtist(id: "34"))
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/artist/34")) == .linkedArtist(id: "34"))
    }

    /// 曲のページはないので、その曲が入っているアルバムを開く。「&」のあとも失わない
    @Test func opensTheAlbumOfASharedSong() {
        let album = AppRoute.album(of: CatalogSong(service: .appleMusic, id: "34"))
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/album/name/12?uo=4&i=34")) == album)
        #expect(OpenLink.route(for: opened("https://music.apple.com/jp/song/name/34")) == album)
    }

    @Test func refusesOtherLinks() {
        for link in ["", "https://example.com/album/1", "https://music.apple.com/jp/artist/name",
                     "https://music.apple.com/jp/music-video/name/1", "https://example.com/artist/1"] {
            #expect(OpenLink.route(for: opened(link)) == nil)
        }
        #expect(OpenLink.route(for: URL(string: "sonomi://open")!) == nil)
        #expect(OpenLink.route(for: NowPlayingLink.url) == nil)
        #expect(OpenLink.isOpenLink(opened("")) && !OpenLink.isOpenLink(NowPlayingLink.url))
    }

    @Test func showsThePageInsteadOfWhatCoversIt() {
        let navigator = AppNavigator()
        navigator.showNowPlaying = true
        navigator.showSettings = true
        navigator.paths[.home] = [.musicLibrary]
        navigator.openLinked(.linkedArtist(id: "34"))
        #expect(!navigator.showNowPlaying && !navigator.showSettings)
        #expect(navigator.paths[.home] == [.musicLibrary, .linkedArtist(id: "34")])
        // 同じものをもう一度共有しても、同じページを重ねない
        navigator.openLinked(.linkedArtist(id: "34"))
        #expect(navigator.paths[.home]?.count == 2)
    }

    /// 署名したショートカットがアプリに入っていて、分かる名前で渡せる
    @Test func carriesTheShortcut() throws {
        let file = try OpenLinkShortcut.prepareFile()
        #expect(file.lastPathComponent == "Sonomiで開く.shortcut")
        // 「で」が「て」と濁点に分かれると、ショートカットを名前で呼び出せない
        #expect(file.absoluteString.hasSuffix("Sonomi%E3%81%A7%E9%96%8B%E3%81%8F.shortcut"))
        // 署名済みのファイルは「AEA1」で始まる。署名がないと、ショートカット App が受け付けない
        #expect(try Data(contentsOf: file).prefix(4) == Data("AEA1".utf8))
        // 2 回目も置き直せる
        #expect(try OpenLinkShortcut.prepareFile() == file)
    }
}
