import Foundation

/// Apple Music（Sonos のサービスID 204）固有の補助。URI の組み立てなど、ほかのサービスと同じ形の処理は AppleMusicAdapter にある
enum AppleMusicSonos {
    /// Sonosで再生中のURIから Apple Music の曲IDを取り出す
    static func catalogSongID(in uri: String) -> String? {
        guard uri.contains("sid=\(StreamingService.appleMusic.sonosServiceID)") else { return nil }
        return uri.firstMatch(#"song(?:%3a|:)(\d+)"#)
    }

    /// カタログのアルバムの ID か（自分のライブラリのアルバムは "l." で始まる）
    static func isCatalogAlbumID(_ id: String) -> Bool { id.allSatisfy(\.isNumber) }
    /// カタログのプレイリスト（pl.）と、自分のライブラリのプレイリスト（p.）は再生できる
    static func isCatalogPlaylistID(_ id: String) -> Bool { id.hasPrefix("pl.") || id.hasPrefix("p.") }
}
