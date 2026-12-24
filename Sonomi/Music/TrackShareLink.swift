import Foundation

/// 再生中の曲を共有するための Web のリンク
enum TrackShareLink {
    /// 引数の意味は `CatalogSong` と同じ。`region` は Apple Music の国（"JP" など）
    static func url(uri: String, liveObjectID: String?, catalogURL: URL? = nil, region: String?) -> URL? {
        guard let song = CatalogSong(uri: uri, liveObjectID: liveObjectID, catalogURL: catalogURL) else { return nil }
        return song.service.adapter.shareURL(songID: song.id, uri: uri, catalogURL: catalogURL, region: region)
    }

    /// Apple が付ける紹介元の印（uo=4）を外す
    static func withoutTracking(_ text: String) -> URL? {
        guard var components = URLComponents(string: text) else { return nil }
        let items = components.queryItems?.filter { $0.name != "uo" } ?? []
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }
}
