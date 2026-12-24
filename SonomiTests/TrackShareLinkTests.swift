import Foundation
import Testing
@testable import Sonomi

struct TrackShareLinkTests {
    private let spotifyID = "4uLU6hMCjMI75M1A2tKUQC"

    @Test func appleMusicSongUsesTheRegion() {
        let uri = "x-sonosapi-hls-static:song%3a6781591910?sid=204&flags=8232&sn=3"
        #expect(TrackShareLink.url(uri: uri, liveObjectID: nil, region: "JP")?.absoluteString
                == "https://music.apple.com/jp/song/6781591910")
        #expect(TrackShareLink.url(uri: uri, liveObjectID: nil, region: "US")?.absoluteString
                == "https://music.apple.com/us/song/6781591910")
    }

    @Test func spotifySongKeepsTheCaseOfItsID() {
        let uri = "x-sonos-spotify:spotify%3atrack%3a\(spotifyID)?sid=12&flags=8232&sn=1"
        #expect(TrackShareLink.url(uri: uri, liveObjectID: nil, region: "JP")?.absoluteString
                == "https://open.spotify.com/track/\(spotifyID)")
    }

    /// Spotify Connect では URI に曲の ID が入らない
    @Test func spotifyConnectUsesTheLiveID() {
        let uri = "x-sonos-vli:RINCON_000000000000001400:2,spotify:0123456789abcdef"
        #expect(TrackShareLink.url(uri: uri, liveObjectID: "spotify:track:\(spotifyID)", region: "JP")?.absoluteString
                == "https://open.spotify.com/track/\(spotifyID)")
        #expect(TrackShareLink.url(uri: uri, liveObjectID: nil, region: "JP") == nil)
    }

    /// 自分のライブラリから再生した曲は、カタログで照合したページを使う。Spotify の曲には使わない
    @Test func librarySongUsesTheCatalogPage() {
        let page = TrackShareLink.withoutTracking("https://music.apple.com/jp/album/amore/6781591897?i=6781591910&uo=4")
        #expect(page?.absoluteString == "https://music.apple.com/jp/album/amore/6781591897?i=6781591910")
        let library = "x-sonos-http:librarytrack%3ai.4YBNe8mIxGvL0gE.mp4?sid=204&flags=8232&sn=3"
        #expect(TrackShareLink.url(uri: library, liveObjectID: nil, catalogURL: page, region: "JP") == page)
        #expect(TrackShareLink.url(uri: library, liveObjectID: nil, region: "JP") == nil)
        let spotify = "x-sonos-vli:RINCON_1:2,spotify:0123456789abcdef"
        #expect(TrackShareLink.url(uri: spotify, liveObjectID: nil, catalogURL: page, region: "JP") == nil)
    }

    @Test(arguments: ["x-sonosapi-stream:s12345?sid=254", "x-sonos-vli:RINCON_1:1,airplay:abc",
                      "x-file-cifs://nas/music/a.flac", ""])
    func songsWithoutAnIDHaveNoLink(uri: String) {
        #expect(TrackShareLink.url(uri: uri, liveObjectID: nil, region: "JP") == nil)
    }
}
