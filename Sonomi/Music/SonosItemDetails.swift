import Foundation

/// Sonos のお気に入りやプレイリストの項目を Apple Music のカタログで引いた、表示用の情報。
/// Sonos は曲名を英語表記（ローマ字）で返し、画像も 400×400 までなので、分かるものはこちらを使う
struct SonosItemDetails: Sendable {
    /// 端末の言語での表記。Sonos の表記のままでよければ nil
    var names: TrackNames?
    var artworkURL: URL?
    /// Apple Music が決めた、`artworkURL` の背景色（`1a2b3c`）
    var artworkColor: String?
    /// Explicit（E マーク）の曲か
    var explicit = false

    /// 調べるものが無い項目（ラジオ、プレイリスト、自分の音楽ファイルなど）と、見つからなかったときは nil。
    /// 通信できないときは、呼び出し元のタスクが続いている間（行が見えている間）、調べ直す
    @MainActor
    static func find(for item: DIDLItem) async -> SonosItemDetails? {
        if let known = albums[item.resURI ?? ""] { return known }
        if let album = album(item) {
            guard let found = await album.service.adapter.details(of: album)?.collection else { return nil }
            let query = SongQuery(title: item.title, artist: item.artist ?? "")
            let names = TrackNames(title: found.title, artist: found.subtitle)
            let details = SonosItemDetails(names: TrackNameLocalizer.needsLookup(query) && found.title != item.title ? names : nil,
                                           artworkURL: found.artworkURL, artworkColor: found.artworkColor)
            albums[item.resURI ?? ""] = details
            return details
        }
        guard let track = CatalogTrack(item) else { return nil }
        let query = item.songQuery
        guard let match = await TrackNameLocalizer.shared.matchRetrying(query, while: { !Task.isCancelled }) else { return nil }
        // 表記を置き換えるのは、Sonos がローマ字で返すサービスの曲だけ
        let localizes = track.service.adapter.hasRomanizedNames && TrackNameLocalizer.needsLookup(query)
        return SonosItemDetails(names: localizes ? match.names(replacing: query) : nil, artworkURL: match.artworkURL,
                                artworkColor: match.artworkColor,
                                explicit: match.explicit == true)
    }

    /// 見つけたアルバム。曲は `TrackNameLocalizer` が覚えている
    @MainActor private static var albums: [String: SonosItemDetails] = [:]

    /// Sonos がローマ字で返すサービスの、カタログのアルバム
    @MainActor private static func album(_ item: DIDLItem) -> CatalogCollection? {
        guard let uri = item.resURI?.removingPercentEncoding, uri.hasPrefix("x-rincon-cpcontainer:"),
              let service = StreamingService.detect(item), service.adapter.hasRomanizedNames, service.adapter.canBrowseCatalog,
              let found = service.adapter.collection(inFavorite: uri), found.kind == .album else { return nil }
        return CatalogCollection(service: service, kind: .album, serviceID: found.id, title: item.title, subtitle: item.artist ?? "")
    }
}
