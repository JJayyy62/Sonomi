import Foundation
import SwiftUI

/// Apple Music（Sonos のサービスID 204）
struct AppleMusicAdapter: StreamingServiceAdapter {
    let displayName = "Apple Music"
    let tint = Color(red: 0.99, green: 0.36, blue: 0.45)
    let appName = "ミュージックアプリ"

    // MARK: Sonos

    let sonosServiceID = 204
    let hasRomanizedNames = true

    func sonosCandidates(for content: ServiceContent, account: ServiceAccount) -> [SonosServiceURI.Candidate] {
        let sid = sonosServiceID
        switch content.kind {
        case .track:
            // カタログの曲（数字の ID）と、自分で取り込んだライブラリの曲（i.）で ID の形が違う
            let isLibrary = content.id.hasPrefix("i.")
            let encoded = "\(isLibrary ? "librarytrack" : "song")%3a\(content.id)"
            return [("x-sonos-http:\(encoded).mp4?sid=\(sid)&flags=\(isLibrary ? 8232 : 8224)&sn=\(account.serial)",
                     SonosServiceURI.metadata("10032020\(encoded)", parent: "1004206calbum%3a", content,
                                              SonosServiceURI.trackClass, account))]
        case .album:
            // カタログのアルバム（数字の ID）と、自分のライブラリのアルバム（l.）で ID の形が違う
            let path = content.id.hasPrefix("l.") ? "libraryalbum%3a" : "album%3a"
            return ["1004206c", "0004206c"].flatMap { prefix -> [SonosServiceURI.Candidate] in
                let objectID = "\(prefix)\(path)\(content.id)"
                let metadata = SonosServiceURI.metadata(objectID, parent: "00020000album%3a", content,
                                                        SonosServiceURI.albumClass, account)
                return [("x-rincon-cpcontainer:\(objectID)?sid=\(sid)&flags=8300&sn=\(account.serial)", metadata),
                        ("x-rincon-cpcontainer:\(objectID)", metadata)]
            }
        case .playlist:
            // カタログのプレイリスト（pl.）と、自分のライブラリのプレイリスト（p.）で ID の形が違う
            let path = content.id.hasPrefix("p.") ? "libraryplaylist%3a" : "playlist%3a"
            let objectID = "1006206c\(path)\(content.id)"
            return [("x-rincon-cpcontainer:\(objectID)?sid=\(sid)&flags=8300&sn=\(account.serial)",
                     SonosServiceURI.metadata(objectID, parent: objectID, content, SonosServiceURI.playlistClass, account))]
        }
    }

    // MARK: ID

    func songID(inURI uri: String, liveObjectID: String?) -> String? { AppleMusicSonos.catalogSongID(in: uri) }

    /// `…/album/…?i=<曲ID>`
    func songID(inCatalogPage url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "i" }?.value
    }

    func collection(inFavorite uri: String) -> (kind: ServiceContent.Kind, id: String)? {
        if let playlist = uri.serviceID(after: "libraryplaylist:") { return (.playlist, playlist) }
        // ライブラリに追加したアルバム（ID が l. で始まる）
        if let album = uri.serviceID(after: "libraryalbum:") { return (.album, album) }
        if let album = uri.serviceID(after: "album:"), album.allSatisfy(\.isNumber) { return (.album, album) }
        // カタログのプレイリスト。ライブラリのもの（libraryplaylist:）は上で返している
        if let playlist = uri.serviceID(after: "playlist:"), playlist.hasPrefix("pl.") { return (.playlist, playlist) }
        return nil
    }

    // MARK: 共有リンク

    func ownsLinks(on host: String) -> Bool { host.hasPrefix("music.apple.com") || host.hasSuffix(".music.apple.com") }

    /// https://music.apple.com/jp/album/{name}/{id}?i={songID}
    func content(in link: ServiceLinkParts) -> ServiceContent? {
        if let songID = link.value("i") { return .song(.appleMusic, id: songID, title: displayName) }
        guard let id = link.path.last else { return nil }
        if let index = link.path.firstIndex(of: "song"), index < link.path.count - 1 {
            return .song(.appleMusic, id: id, title: displayName)
        }
        if link.path.contains("album") { return .album(.appleMusic, id: id, title: displayName) }
        if link.path.contains("playlist") { return .playlist(.appleMusic, id: id, title: displayName) }
        return nil
    }

    /// https://music.apple.com/jp/artist/{name}/{id}。Sonos ではアーティストを再生できないので、`content(in:)` とは分ける
    func artistID(inLink link: String) -> String? {
        guard let url = URL(string: link), let host = url.host()?.lowercased(), ownsLinks(on: host) else { return nil }
        let path = ServiceLinkParts(url).path
        guard path.contains("artist"), let id = path.last, id.allSatisfy(\.isNumber) else { return nil }
        return id
    }

    func shareURL(songID: String, uri: String, catalogURL: URL?, region: String?) -> URL? {
        // 照合した曲は、見つかった国のページをそのまま使う（端末の地域のストアにないこともあるため）
        if AppleMusicSonos.catalogSongID(in: uri) == nil { return catalogURL }
        return URL(string: "https://music.apple.com/\((region ?? "JP").lowercased())/song/\(songID)")
    }

    func sharePage(of content: ServiceContent, region: String) -> URL? {
        guard let item = CatalogItem(content) else { return nil }
        let kind = switch item.kind {
        case .track: "song"
        case .album: "album"
        case .playlist: "playlist"
        }
        return URL(string: "https://music.apple.com/\(region.lowercased())/\(kind)/\(item.id)")
    }

    func preview(of link: URL) async -> LinkPreview? {
        guard let content = ServiceLink.parse(link.absoluteString), let found = await summary(of: content, link: link)
        else { return nil }
        return LinkPreview(title: found.title, artworkURL: found.artworkURL)
    }

    func isExplicit(_ content: ServiceContent, link: URL) async -> Bool {
        await summary(of: content, link: link)?.explicit == true
    }

    /// 共有リンクの国（music.apple.com/jp/... の jp）のストアで引く
    private func summary(of content: ServiceContent, link: URL) async -> (title: String, artworkURL: URL?, explicit: Bool)? {
        let country = link.pathComponents.dropFirst().first.flatMap { $0.count == 2 ? $0 : nil }
        return try? await AppleMusicCatalog.shared.summary(of: content, storefront: country ?? AppleMusicCatalog.storefront)
    }

    // MARK: カタログ

    @MainActor var isConnected: Bool { AppleMusicService.shared.isAuthorized }
    @MainActor var connectionStatus: String { isConnected ? "連携済み" : "未連携" }
    /// 自分のライブラリにだけあるアルバムには、アーティストのページがない
    func hasArtistPage(albumID: String) -> Bool { AppleMusicSonos.isCatalogAlbumID(albumID) }

    @MainActor func details(of collection: CatalogCollection) async -> CollectionDetails? {
        let id = collection.serviceID
        // カタログにもあるライブラリのアルバムは、ジャンルや音質も分かるカタログのほうで調べる
        if collection.kind == .album, let catalogID = collection.catalogID,
           var details = try? await AppleMusicCatalog.shared.albumDetails(catalogID) {
            details.collection.serviceID = id
            details.collection.catalogID = catalogID
            return details
        }
        switch collection.kind {
        case .album where id.hasPrefix("l."), .playlist where id.hasPrefix("p."):
            return await AppleMusicService.shared.libraryDetails(of: collection).map { CollectionDetails(collection: $0) }
        case .album: return try? await AppleMusicCatalog.shared.albumDetails(id)
        case .playlist: return try? await AppleMusicCatalog.shared.playlistDetails(id)
        default: return nil
        }
    }

    /// 自分のライブラリにだけあるアルバム（カタログの ID がないもの）では nil
    @MainActor func extras(ofAlbum album: CatalogCollection) async -> AlbumExtras? {
        let id = album.catalogID ?? album.serviceID
        guard AppleMusicSonos.isCatalogAlbumID(id) else { return nil }
        return try? await AppleMusicCatalog.shared.albumExtras(id)
    }

    @MainActor func tracks(of collection: CatalogCollection) async throws -> [CatalogTrack] {
        let id = collection.serviceID
        switch collection.kind {
        case .album where id.hasPrefix("l."):
            if let tracks = try? await AppleMusicService.shared.libraryTracks(of: collection), !tracks.isEmpty { return tracks }
            return try await AppleMusicService.shared.deviceLibraryAlbumTracks(id: id, name: collection.title)
        case .album:
            return try await AppleMusicCatalog.shared.albumTracks(id)
        case .playlist where id.hasPrefix("p."):
            // Apple Music API が使えなければ、端末のライブラリから読む
            if let tracks = try? await AppleMusicService.shared.libraryTracks(of: collection), !tracks.isEmpty { return tracks }
            return try await AppleMusicService.shared.deviceLibraryPlaylistTracks(id: id, name: collection.title)
        case .playlist:
            return try await AppleMusicCatalog.shared.playlistTracks(id)
        default:
            return []
        }
    }

    @MainActor func album(ofSong songID: String) async throws -> CatalogCollection {
        try await AppleMusicCatalog.shared.album(ofSong: songID)
    }

    /// ID が分からない曲（自分のライブラリの曲）のアルバム。
    /// カタログで照合した曲が別のアルバムのものなら、間違ったアルバムを開かずに失敗にする
    @MainActor func album(matching track: CatalogTrack) async throws -> CatalogCollection {
        let match = await TrackNameLocalizer.shared.match(
            SongQuery(title: track.title, artist: track.artist, album: track.album, duration: track.duration ?? 0))
        guard let wanted = track.album, let match, let song = match.catalogSong else { throw URLError(.resourceUnavailable) }
        // Sonos は英語表記（ローマ字）で返すので、英語表記のアルバム名とも比べる
        guard [match.album, match.english?.album].compactMap({ $0 }).contains(where: { RecordingMatch.isSameAlbum($0, wanted) })
        else { throw URLError(.resourceUnavailable) }
        return try await album(ofSong: song.id)
    }

    @MainActor func artist(ofSong songID: String) async throws -> CatalogArtist {
        try await AppleMusicCatalog.shared.artist(ofSong: songID)
    }

    @MainActor func artist(ofAlbum albumID: String) async throws -> CatalogArtist {
        try await AppleMusicCatalog.shared.artist(ofAlbum: albumID)
    }

    @MainActor func albums(of artist: CatalogArtist) async throws -> [CatalogCollection] {
        try await AppleMusicCatalog.shared.artistAlbums(artist.serviceID)
    }

    @MainActor func topTracks(of artist: CatalogArtist) async -> [CatalogTrack] {
        (try? await AppleMusicCatalog.shared.topSongs(artist.serviceID)) ?? []
    }
}
