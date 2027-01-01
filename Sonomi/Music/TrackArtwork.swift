import Foundation

/// 曲のジャケットの URL を調べる。
///
/// 端末のミュージックライブラリの曲（Sonos のお気に入りのプレイリストなど）は、画像の URL が `musickit://` になる。
/// `URLSession` で読めるはずのものだが、読めないこともあるので、実際に読めたときだけ使い、
/// 読めなければ Apple のカタログで同じ曲を探す
enum TrackArtwork {
    static func url(for track: CatalogTrack) async -> URL? {
        if let url = track.artworkURL {
            if url.scheme?.hasPrefix("http") == true { return url }
            if await ImageLoader.shared.image(for: url, pixels: 200) != nil { return url }
        }
        guard track.service == .appleMusic, !Task.isCancelled else { return nil }
        let query = SongQuery(title: track.title, artist: track.artist, album: track.album, duration: track.duration ?? 0,
                              catalogSongID: track.serviceID.nilIfEmpty)
        return await TrackNameLocalizer.shared.matchRetrying(query, while: { !Task.isCancelled })?.artworkURL
    }

    /// プレイリストの表紙（`artworkURL`）が読めないときに、代わりに使う画像。読めるなら空。
    ///
    /// 自分で画像を設定したプレイリストでは、Sonos のお気に入りが持つ URL は 1 日で期限が切れる。
    /// サービスに聞き直した表紙、端末のライブラリにある表紙、曲のジャケットの順に試す
    ///
    /// `tracks` を渡さなければ、曲のジャケットが要るときにだけ曲の一覧を読み込む
    @MainActor
    static func fallbackCovers(for playlist: CatalogCollection, tracks: [CatalogTrack]? = nil) async -> [URL] {
        if let known = foundCovers[playlist] { return known }
        if let url = playlist.artworkURL, await ImageLoader.shared.image(for: url) != nil { return [] }
        if let url = await playlist.service.adapter.details(of: playlist)?.collection.artworkURL, url != playlist.artworkURL,
           await ImageLoader.shared.image(for: url) != nil {
            foundCovers[playlist] = [url]
            return [url]
        }
        if playlist.service == .appleMusic, playlist.serviceID.hasPrefix("p."),
           let url = await AppleMusicService.shared.deviceLibraryPlaylistArtwork(id: playlist.serviceID, name: playlist.title),
           await ImageLoader.shared.image(for: url) != nil {
            foundCovers[playlist] = [url]
            return [url]
        }
        var songs = tracks ?? []
        if tracks == nil { songs = (try? await playlist.service.adapter.tracks(of: playlist)) ?? [] }
        let wanted = coverTracks(of: songs)
        var covers: [URL] = []
        for track in wanted {
            if let url = await url(for: track) { covers.append(url) }
        }
        // 通信できずに足りないときは覚えず、次に表示したときに調べ直す
        if !covers.isEmpty, covers.count == wanted.count { foundCovers[playlist] = covers }
        return covers
    }

    /// 見つけた代わりの表紙。ホームのカードとプレイリストの画面で使い回す
    @MainActor private static var foundCovers: [CatalogCollection: [URL]] = [:]

    /// 表紙のないプレイリストの表紙に使う曲。Apple Music と同じく、初めの 4 枚のアルバムから 1 曲ずつ選ぶ。
    /// アルバムが 4 枚に満たなければ、初めの 1 曲だけ
    static func coverTracks(of tracks: [CatalogTrack]) -> [CatalogTrack] {
        var albums: Set<String> = []
        let firsts = tracks.filter { albums.insert($0.album ?? $0.title).inserted }
        return Array(firsts.prefix(firsts.count >= 4 ? 4 : 1))
    }
}
