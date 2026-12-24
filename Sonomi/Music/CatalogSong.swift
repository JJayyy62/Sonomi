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
        let spotifyPattern = #"spotify(?:%3a|:)track(?:%3a|:)([a-z0-9]{22})(?![a-z0-9])"#
        if let id = AppleMusicSonos.catalogSongID(in: uri) {
            self.init(service: .appleMusic, id: id)
        } else if let id = uri.firstMatch(spotifyPattern) ?? liveObjectID?.firstMatch(spotifyPattern) {
            self.init(service: .spotify, id: id)
        } else if StreamingService.detect(in: uri) == .appleMusic, let catalogURL,
                  let id = URLComponents(url: catalogURL, resolvingAgainstBaseURL: false)?
                      .queryItems?.first(where: { $0.name == "i" })?.value {
            // Spotify の曲を Apple のカタログと照合した結果は使わない（聴いているサービスのページを開く）
            self.init(service: .appleMusic, id: id)
        } else {
            return nil
        }
    }

    init(service: StreamingService, id: String) {
        self.service = service
        self.id = id
    }
}

extension TrackNameLocalizer.CatalogMatch {
    /// 照合した曲
    var catalogSong: CatalogSong? {
        guard let id = songURL.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?
                  .queryItems?.first(where: { $0.name == "i" })?.value else { return nil }
        return CatalogSong(service: .appleMusic, id: id)
    }
}
