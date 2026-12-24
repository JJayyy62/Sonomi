import Foundation

/// 再生中の曲が、どのサービスのどの曲か（アルバム・アーティストのページや、共有リンクを調べるため）
struct CatalogSong: Hashable, Sendable {
    var service: StreamingService
    var id: String

    /// - Parameters:
    ///   - uri: Sonos の再生 URI
    ///   - liveObjectID: スピーカーから届く曲の ID（"spotify:track:…"）。Spotify Connect では URI に曲の ID が入らないので使う
    ///   - catalogURL: Apple のカタログで照合した曲のページ（`…/album/…?i=<曲ID>`）。Apple Music でも、
    ///     自分のライブラリから再生した曲は URI に公開の曲 ID が入らないので使う
    /// - Returns: 曲の ID が分からない曲（ラジオ・AirPlay など）は nil
    init?(uri: String, liveObjectID: String?, catalogURL: URL? = nil) {
        for service in StreamingService.allCases {
            if let id = service.adapter.songID(inURI: uri, liveObjectID: liveObjectID) {
                self.init(service: service, id: id)
                return
            }
        }
        // Spotify の曲を Apple のカタログと照合した結果は使わない（聴いているサービスのページを開く）
        guard let catalogURL, let service = StreamingService.detect(in: uri),
              let id = service.adapter.songID(inCatalogPage: catalogURL) else { return nil }
        self.init(service: service, id: id)
    }

    init(service: StreamingService, id: String) {
        self.service = service
        self.id = id
    }
}

extension TrackNameLocalizer.CatalogMatch {
    /// 照合した曲
    var catalogSong: CatalogSong? {
        songURL.flatMap(AppleMusicAdapter().songID(inCatalogPage:)).map { CatalogSong(service: .appleMusic, id: $0) }
    }
}
