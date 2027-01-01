import Foundation
import Testing
@testable import Sonomi

/// 音楽サービスごとに違う部分（Sonos に渡す URI、共有リンク、サービスの判定）が変わっていないこと
struct ServiceBehaviorTests {
    private func candidates(_ content: ServiceContent) -> [String] {
        let account = ServiceAccount(serial: 3, desc: "DESC")
        return SonosServiceURI.candidates(for: content, account: account).map(\.uri)
    }

    @Test func appleMusicURIs() {
        #expect(candidates(.song(.appleMusic, id: "1", title: "t"))
                == ["x-sonos-http:song%3a1.mp4?sid=204&flags=8224&sn=3"])
        #expect(candidates(.album(.appleMusic, id: "2", title: "t")) == [
            "x-rincon-cpcontainer:1004206calbum%3a2?sid=204&flags=8300&sn=3", "x-rincon-cpcontainer:1004206calbum%3a2",
            "x-rincon-cpcontainer:0004206calbum%3a2?sid=204&flags=8300&sn=3", "x-rincon-cpcontainer:0004206calbum%3a2",
        ])
        #expect(candidates(.album(.appleMusic, id: "l.a", title: "t")).first
                == "x-rincon-cpcontainer:1004206clibraryalbum%3al.a?sid=204&flags=8300&sn=3")
        #expect(candidates(.playlist(.appleMusic, id: "pl.a", title: "t"))
                == ["x-rincon-cpcontainer:1006206cplaylist%3apl.a?sid=204&flags=8300&sn=3"])
        #expect(candidates(.playlist(.appleMusic, id: "p.a", title: "t"))
                == ["x-rincon-cpcontainer:1006206clibraryplaylist%3ap.a?sid=204&flags=8300&sn=3"])
    }

    @Test func spotifyURIs() {
        #expect(candidates(.song(.spotify, id: "1", title: "t")) == [
            "x-sonos-spotify:spotify%3Atrack%3A1?sid=12&flags=8232&sn=3",
            "x-sonos-spotify:spotify%3Atrack%3A1?sid=12&flags=8224&sn=3",
        ])
        #expect(candidates(.album(.spotify, id: "2", title: "t")) == [
            "x-rincon-cpcontainer:1006206cspotify%3Aalbum%3A2?sid=12&flags=8300&sn=3",
            "x-rincon-cpcontainer:1004206cspotify%3Aalbum%3A2?sid=12&flags=8300&sn=3",
            "x-rincon-cpcontainer:0004206cspotify%3Aalbum%3A2?sid=12&flags=8300&sn=3",
        ])
        #expect(candidates(.playlist(.spotify, id: "3", title: "t")) == [
            "x-rincon-cpcontainer:1006206cspotify%3Aplaylist%3A3?sid=12&flags=8300&sn=3",
            "x-rincon-cpcontainer:0006206cspotify%3Aplaylist%3A3?sid=12&flags=8300&sn=3",
        ])
    }

    @Test func readsShareLinks() {
        #expect(ServiceLink.parse("https://open.spotify.com/intl-ja/track/abc?si=1")
                == .song(.spotify, id: "abc", title: "Spotify"))
        #expect(ServiceLink.parse(" spotify:album:abc ") == .album(.spotify, id: "abc", title: "Spotify"))
        #expect(ServiceLink.parse("聴こう https://open.spotify.com/playlist/xyz")
                == .playlist(.spotify, id: "xyz", title: "Spotify"))
        #expect(ServiceLink.parse("https://music.apple.com/jp/album/name/12?i=34")
                == .song(.appleMusic, id: "34", title: "Apple Music"))
        #expect(ServiceLink.parse("https://music.apple.com/jp/song/name/56")
                == .song(.appleMusic, id: "56", title: "Apple Music"))
        #expect(ServiceLink.parse("https://music.apple.com/jp/album/name/12")
                == .album(.appleMusic, id: "12", title: "Apple Music"))
        #expect(ServiceLink.parse("https://geo.music.apple.com/jp/playlist/name/pl.9")
                == .playlist(.appleMusic, id: "pl.9", title: "Apple Music"))
        for other in ["https://example.com/track/1", "https://open.spotify.com/artist/1", "spotify:artist:1",
                      "https://music.apple.com/jp/artist/a/1", "hello", ""] {
            #expect(ServiceLink.parse(other) == nil)
        }
    }

    @Test func detectsTheService() {
        #expect(StreamingService.detect(in: "x-sonos-spotify:spotify%3atrack%3aa?sid=12&sn=1") == .spotify)
        #expect(StreamingService.detect(in: "x-sonos-vli:RINCON_1:2,spotify:0123") == .spotify)
        #expect(StreamingService.detect(in: "x-sonos-http:song%3a1.mp4?sid=204&flags=8224&sn=3") == .appleMusic)
        #expect(StreamingService.detect(in: "x?flags=1&sid=204") == .appleMusic)
        #expect(StreamingService.detect(in: "SA_RINCON52231_X_#Svc52231-0-Token") == .appleMusic)
        #expect(StreamingService.detect(in: "SA_RINCON3079_X_#Svc3079-0-Token") == .spotify)
        #expect(StreamingService.detect(in: "x-sonosapi-stream:s1?sid=254&flags=1") == nil)
        #expect(StreamingService.detect(in: "x?sid=2040&sn=1") == nil)
        #expect(StreamingService.appleMusic.serial(in: "x?sid=204&flags=1&sn=7") == 7)
        #expect(StreamingService.spotify.desc(in: "<desc>SA_RINCON3079_X_#Svc3079-ab-Token</desc>")
                == "SA_RINCON3079_X_#Svc3079-ab-Token")
    }
}

extension ServiceBehaviorTests {
    /// Sonos のお気に入りのうち、開いて曲を並べられるもの
    @Test func readsCollectionsInFavorites() {
        func collection(_ service: StreamingService, _ uri: String) -> String? {
            service.adapter.collection(inFavorite: uri).map { "\($0.kind.rawValue) \($0.id)" }
        }
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1006206clibraryplaylist:p.a?sid=204&sn=1") == "playlist p.a")
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1004206clibraryalbum:l.a?sid=204") == "album l.a")
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1004206calbum:12?sid=204") == "album 12")
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1004206calbum:a1?sid=204") == nil)
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1006206cplaylist:pl.a?sid=204") == "playlist pl.a")
        #expect(collection(.appleMusic, "x-rincon-cpcontainer:1006206cplaylist:a?sid=204") == nil)
        #expect(collection(.spotify, "x-rincon-cpcontainer:1006206cspotify:playlist:aB?sid=12") == "playlist aB")
        #expect(collection(.spotify, "x-rincon-cpcontainer:1006206cSpotify:Album:aB?sid=12") == "album aB")
        #expect(collection(.spotify, "x-rincon-cpcontainer:1006206cspotify:artist:aB?sid=12") == nil)
    }

    /// Spotify だけ、キューに追加せずローカル API で再生する
    @Test func onlySpotifyPlaysThroughTheLocalAPI() {
        #expect(StreamingService.spotify.adapter.localAPIObjectID(of: .album(.spotify, id: "a", title: "")) == "spotify:album:a")
        #expect(StreamingService.appleMusic.adapter.localAPIObjectID(of: .album(.appleMusic, id: "1", title: "")) == nil)
    }

    @Test func webLinks() {
        #expect(StreamingService.spotify.adapter.webURL(for: .playlist(.spotify, id: "a", title: ""))?.absoluteString
                == "https://open.spotify.com/playlist/a")
        #expect(StreamingService.appleMusic.adapter.webURL(for: .album(.appleMusic, id: "1", title: "")) == nil)
        #expect(StreamingService.allCases.map(\.adapter.appName) == ["ミュージックアプリ", "Spotifyアプリ"])
    }
}
