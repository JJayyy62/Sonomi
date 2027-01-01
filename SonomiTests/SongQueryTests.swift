import Foundation
import Testing
@testable import Sonomi

/// 曲を探す手がかりと、端末に保存するときの鍵（変えると、保存した歌詞や曲名が使えなくなる）
struct SongQueryTests {
    private let uri = "x-sonos-http:song%3a123.mp4?sid=204&flags=8224&sn=3"

    @MainActor @Test func lyricsKeysStayTheSame() {
        #expect(LyricsStore.key(SongQuery(title: "Lemon", artist: "米津玄師", album: "Lemon", duration: 255.9,
                                          catalogSongID: "12")) == "lemon|米津玄師|id:12")
        #expect(LyricsStore.key(SongQuery(title: "Lemon", artist: "K", album: "BOOTLEG", duration: 255.9))
                == "lemon|k|bootleg|255")
        #expect(LyricsStore.key(SongQuery(title: "Lemon", artist: "K")) == "lemon|k||0")
    }

    @Test func nameKeysStayTheSame() {
        let country = AppleMusicCatalog.storefront
        #expect(TrackNameLocalizer.cacheKey(SongQuery(title: "Lemon", artist: "K", album: "B", duration: 1, catalogSongID: "12"))
                == "\(country)|id:12")
        #expect(TrackNameLocalizer.cacheKey(SongQuery(title: "Lemon", artist: "K", album: "BOOTLEG", duration: 255.9))
                == "\(country)|q:lemon|k|bootleg|255")
        #expect(TrackNameLocalizer.cacheKey(SongQuery(title: "Lemon", artist: "K")) == "\(country)|q:lemon|k||0")
    }

    @Test func comesFromAnyKindOfTrack() {
        let expected = SongQuery(title: "曲", artist: "人", album: "盤", duration: 200, catalogSongID: "123")
        let track = TrackInfo(title: "曲", artist: "人", album: "盤", artworkURL: nil, uri: uri, duration: 200,
                              trackNumber: 1, kind: .track, resAttributes: [:], rawMetadata: "")
        #expect(track.songQuery == expected)
        let live = SonosLiveConnection.Track(name: "曲", artist: "人", album: "盤", durationMillis: 200_000,
                                             objectID: "song:123", serviceID: "204")
        #expect(live.songQuery == expected)
        #expect(DIDLItem(id: "1", title: "曲", creator: "人", album: "盤", resURI: uri, duration: "0:03:20").songQuery
                == expected)
        #expect(DIDLItem(id: "1", title: "曲").songQuery == SongQuery(title: "曲"))
    }

    /// スピーカーから直接届く曲のうち、カタログで日本語表記を調べるのは、ローマ字で届く Apple Music の曲だけ
    @Test(.enabled(if: TrackNameLocalizer.prefersJapanese)) func looksUpOnlyRomanizedNames() {
        func lookup(_ name: String, service: String?) -> SongQuery? {
            SonosLiveConnection.Track(name: name, artist: "人", objectID: "song:123", serviceID: service).localizationQuery
        }
        #expect(lookup("Arukuaround", service: "204")?.catalogSongID == "123")
        #expect(lookup("アルクアラウンド", service: "204") == nil)
        #expect(lookup("Arukuaround", service: "12") == nil)
        #expect(lookup("Arukuaround", service: nil) == nil)
    }

    /// 表記が変わるときだけ、置き換える名前を返す
    @Test func replacesOnlyDifferentNames() {
        let match = TrackNameLocalizer.CatalogMatch(title: "アルクアラウンド", artist: "サカナクション")
        #expect(match.names(replacing: SongQuery(title: "Arukuaround", artist: "sakanaction", album: "kikUUiki"))
                == TrackNames(title: "アルクアラウンド", artist: "サカナクション", album: "kikUUiki"))
        #expect(match.names(replacing: SongQuery(title: "アルクアラウンド", artist: "サカナクション")) == nil)
    }
}
