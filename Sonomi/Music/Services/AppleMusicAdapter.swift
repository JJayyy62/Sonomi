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
            let encoded = "song%3a\(content.id)"
            return [("x-sonos-http:\(encoded).mp4?sid=\(sid)&flags=8224&sn=\(account.serial)",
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

    func shareURL(songID: String, uri: String, catalogURL: URL?, region: String?) -> URL? {
        // 照合した曲は、見つかった国のページをそのまま使う（端末の地域のストアにないこともあるため）
        if AppleMusicSonos.catalogSongID(in: uri) == nil { return catalogURL }
        return URL(string: "https://music.apple.com/\((region ?? "JP").lowercased())/song/\(songID)")
    }

    func preview(of link: URL) async -> LinkPreview? {
        guard let html = await HTTP.page(link), let title = AppleMusicPage.title(in: html) else { return nil }
        return LinkPreview(title: title, artworkURL: AppleMusicPage.squareArtwork(in: html))
    }

    /// iTunes Search API の lookup の trackExplicitness / collectionExplicitness で調べる
    func isExplicit(_ content: ServiceContent, link: URL) async -> Bool {
        // 共有リンクの国（music.apple.com/jp/... の jp）のストアで引く
        let storefront = link.pathComponents.dropFirst().first.flatMap { $0.count == 2 ? $0 : nil }
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [URLQueryItem(name: "id", value: content.id),
                                 URLQueryItem(name: "country", value: storefront ?? Locale.current.region?.identifier ?? "us")]
        struct Response: Decodable {
            struct Item: Decodable { let wrapperType: String?; let trackExplicitness: String?; let collectionExplicitness: String? }
            let results: [Item]
        }
        guard let endpoint = components.url, let data = await HTTP.data(from: endpoint),
              let item = (try? JSONDecoder().decode(Response.self, from: data))?.results.first else { return false }
        let rating = item.wrapperType == "collection" ? item.collectionExplicitness : item.trackExplicitness
        return rating == "explicit"
    }

    // MARK: カタログ

    @MainActor var isConnected: Bool { AppleMusicService.shared.isAuthorized }
    @MainActor var connectionStatus: String { isConnected ? "連携済み" : "未連携" }
    /// 公開検索 API（`ITunesCatalog`）で調べるので、連携していなくても使える
    let catalogNeedsConnection = false

    /// 自分のライブラリにだけあるアルバムには、アーティストのページがない
    func hasArtistPage(albumID: String) -> Bool { AppleMusicSonos.isCatalogAlbumID(albumID) }

    @MainActor func tracks(of collection: CatalogCollection) async throws -> [CatalogTrack] {
        let id = collection.serviceID
        switch collection.kind {
        case .album where id.hasPrefix("l."):
            // ライブラリのアルバムは、端末のミュージックライブラリから読む
            return try await AppleMusicService.shared.deviceLibraryAlbumTracks(id: id, name: collection.title)
        case .album:
            return try await ITunesCatalog.albumTracks(id)
        case .playlist where id.hasPrefix("p."):
            // Apple Music API（開発者トークンが必要）が使えなければ、端末のライブラリから読む
            if AppleMusicService.shared.apiAvailable != false,
               let tracks = try? await AppleMusicService.shared.libraryPlaylistTracks(id), !tracks.isEmpty {
                return tracks
            }
            return try await AppleMusicService.shared.deviceLibraryPlaylistTracks(id: id, name: collection.title)
        default:
            return []
        }
    }

    @MainActor func album(ofSong songID: String) async throws -> CatalogCollection {
        try await ITunesCatalog.album(ofSong: songID)
    }

    /// ID が分からない曲（自分のライブラリの曲）のアルバム。
    /// カタログで照合した曲が別のアルバムのものなら、間違ったアルバムを開かずに失敗にする
    @MainActor func album(matching track: CatalogTrack) async throws -> CatalogCollection {
        let match = await TrackNameLocalizer.shared.match(
            SongQuery(title: track.title, artist: track.artist, album: track.album, duration: track.duration ?? 0))
        guard let wanted = track.album, let match, let song = match.catalogSong else { throw URLError(.resourceUnavailable) }
        if match.album.map({ RecordingMatch.isSameAlbum($0, wanted) }) != true {
            // Sonos は英語表記（ローマ字）で返すので、米国のストアでのアルバム名とも比べる
            let english = try await ITunesCatalog.albumName(ofSong: song.id, country: "us")
            guard let english, RecordingMatch.isSameAlbum(english, wanted) else { throw URLError(.resourceUnavailable) }
        }
        return try await album(ofSong: song.id)
    }

    @MainActor func artist(ofSong songID: String) async throws -> CatalogArtist {
        try await ITunesCatalog.artist(ofSongOrAlbum: songID)
    }

    @MainActor func artist(ofAlbum albumID: String) async throws -> CatalogArtist {
        try await ITunesCatalog.artist(ofSongOrAlbum: albumID)
    }

    @MainActor func albums(of artist: CatalogArtist) async throws -> [CatalogCollection] {
        try await ITunesCatalog.artistAlbums(artist.serviceID)
    }

    @MainActor func topTracks(of artist: CatalogArtist) async -> [CatalogTrack] {
        await ITunesCatalog.artistSongs(artist.serviceID)
    }
}

/// Apple Music の Web ページ（ログイン不要）の meta タグに入っている名前と画像
enum AppleMusicPage {
    static func title(in html: String) -> String? { meta(in: html, attribute: "name", key: "apple:title") }

    /// ページの代表画像（og:image）を、正方形に切り抜いたもの。og:image は横長に切り抜かれているので、
    /// Apple の画像サーバーの指定を正方形（600×600 の中央切り抜き）に変える
    static func squareArtwork(in html: String) -> URL? {
        meta(in: html, attribute: "property", key: "og:image").flatMap { image -> URL? in
            // 例: …/xxx.jpg/1200x630wp-60.jpg → …/xxx.jpg/600x600cc.jpg
            let base = image.components(separatedBy: "?")[0]
            guard let slash = base.range(of: "/", options: .backwards) else { return URL(string: image) }
            return URL(string: base[..<slash.lowerBound] + "/600x600cc.jpg")
        }
    }

    private static func meta(in html: String, attribute: String, key: String) -> String? {
        guard let start = html.range(of: "<meta \(attribute)=\"\(key)\" content=\"") else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let value = String(rest[..<end])
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        return value.isEmpty ? nil : value
    }
}
