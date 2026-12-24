import Foundation
import SwiftUI

/// Spotify（Sonos のサービスID 12）
struct SpotifyAdapter: StreamingServiceAdapter {
    let displayName = "Spotify"
    let tint = Color(red: 0.27, green: 0.86, blue: 0.47)

    // MARK: Sonos

    let sonosServiceID = 12

    func recognizes(_ text: String) -> Bool {
        text.hasPrefix("x-sonos-spotify:") || text.contains("spotify%3a") || text.contains("spotify:")
    }

    /// 実際の Sonos のお気に入り（Spotify のアルバム）では次の形だった。これに合わせ、合わない場合に備えて従来の形も試す
    /// `x-rincon-cpcontainer:1006206cspotify%3Aalbum%3A<ID>?sid=12&flags=8300&sn=<番号>`
    /// （メタデータの id も同じ、parentID は id と同じ、class は playlistContainer、desc は `SA_RINCON3079_X_#Svc3079-<トークン>-Token`）
    func sonosCandidates(for content: ServiceContent, account: ServiceAccount) -> [SonosServiceURI.Candidate] {
        let encoded = "spotify%3A\(content.kind.rawValue)%3A\(content.id)"
        let query = "sid=\(sonosServiceID)&flags=8300&sn=\(account.serial)"
        let real = "1006206c\(encoded)"
        func container(_ id: String, parent: String, _ upnpClass: String) -> SonosServiceURI.Candidate {
            ("x-rincon-cpcontainer:\(id)?\(query)", SonosServiceURI.metadata(id, parent: parent, content, upnpClass, account))
        }
        switch content.kind {
        case .track:
            return [8232, 8224].map { flags in
                ("x-sonos-spotify:\(encoded)?sid=\(sonosServiceID)&flags=\(flags)&sn=\(account.serial)",
                 SonosServiceURI.metadata("00032020\(encoded)", parent: "", content, SonosServiceURI.trackClass, account))
            }
        case .album:
            return [container(real, parent: real, SonosServiceURI.playlistClass),
                    container("1004206c\(encoded)", parent: "", SonosServiceURI.albumClass),
                    container("0004206c\(encoded)", parent: "", SonosServiceURI.albumClass)]
        case .playlist:
            return [container(real, parent: real, SonosServiceURI.playlistClass),
                    container("0006206c\(encoded)", parent: "", SonosServiceURI.playlistClass)]
        }
    }

    /// Spotify は、Sonos が UPnP での追加を拒否する（純正アプリが保存したお気に入りでも「アクセスを拒否」）ため、
    /// 純正 Sonos アプリと同じローカル API で再生する
    func localAPIObjectID(of content: ServiceContent) -> String? { "spotify:\(content.kind.rawValue):\(content.id)" }

    // MARK: ID

    /// Spotify Connect では URI に曲の ID が入らないので、スピーカーから届く ID（"spotify:track:…"）も見る
    func songID(inURI uri: String, liveObjectID: String?) -> String? {
        let pattern = #"spotify(?:%3a|:)track(?:%3a|:)([a-z0-9]{22})(?![a-z0-9])"#
        return uri.firstMatch(pattern) ?? liveObjectID?.firstMatch(pattern)
    }

    func collection(inFavorite uri: String) -> (kind: ServiceContent.Kind, id: String)? {
        for kind in [ServiceContent.Kind.playlist, .album] {
            if let id = uri.serviceID(after: "spotify:\(kind.rawValue):") { return (kind, id) }
        }
        return nil
    }

    // MARK: 共有リンク

    func ownsLinks(on host: String) -> Bool { host.hasSuffix("spotify.com") }

    /// https://open.spotify.com/(intl-ja/)track/{id}
    func content(in link: ServiceLinkParts) -> ServiceContent? {
        for kind in [ServiceContent.Kind.track, .album, .playlist] {
            if let index = link.path.firstIndex(of: kind.rawValue), link.path.indices.contains(index + 1) {
                return ServiceContent(service: .spotify, kind: kind, id: link.path[index + 1], title: displayName)
            }
        }
        return nil
    }

    /// spotify:track:xxxx 形式
    func content(inURI text: String) -> ServiceContent? {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[0] == "spotify", let kind = ServiceContent.Kind(rawValue: parts[1]) else { return nil }
        return ServiceContent(service: .spotify, kind: kind, id: parts[2], title: displayName)
    }

    func webURL(for content: ServiceContent) -> URL? {
        URL(string: "https://open.spotify.com/\(content.kind.rawValue)/\(content.id)")
    }

    func shareURL(songID: String, uri: String, catalogURL: URL?, region: String?) -> URL? {
        webURL(for: .song(.spotify, id: songID, title: ""))
    }

    /// 公開されている oEmbed（ログイン不要）から名前と画像を取る
    func preview(of link: URL) async -> LinkPreview? {
        var components = URLComponents(string: "https://open.spotify.com/oembed")!
        components.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        struct OEmbed: Decodable { let title: String?; let thumbnail_url: String? }
        guard let endpoint = components.url, let data = await HTTP.data(from: endpoint),
              let embed = try? JSONDecoder().decode(OEmbed.self, from: data), let title = embed.title else { return nil }
        return LinkPreview(title: title, artworkURL: embed.thumbnail_url.flatMap(URL.init(string:)))
    }

    /// 埋め込みプレーヤーのページ（ログイン不要）にある isExplicit。アルバムは Explicit の曲が 1 つでもあれば Explicit
    func isExplicit(_ content: ServiceContent, link: URL) async -> Bool {
        guard let embed = URL(string: "https://open.spotify.com/embed/\(content.kind.rawValue)/\(content.id)"),
              let html = await HTTP.page(embed) else { return false }
        return html.contains("\"isExplicit\":true")
    }

    // MARK: カタログ

    @MainActor var isConnected: Bool { SpotifyService.shared.isConnected }
    @MainActor var connectionStatus: String {
        isConnected ? "ログイン済み" : (SpotifyService.shared.clientID.isEmpty ? "未設定" : "未ログイン")
    }

    @MainActor func tracks(of collection: CatalogCollection) async throws -> [CatalogTrack] {
        try await SpotifyService.shared.tracks(of: collection)
    }

    @MainActor func album(ofSong songID: String) async throws -> CatalogCollection {
        try await SpotifyService.shared.album(ofTrack: songID)
    }

    @MainActor func artist(ofSong songID: String) async throws -> CatalogArtist {
        try await SpotifyService.shared.artist(ofTrack: songID)
    }

    @MainActor func artist(ofAlbum albumID: String) async throws -> CatalogArtist {
        try await SpotifyService.shared.artist(ofAlbum: albumID)
    }

    @MainActor func albums(of artist: CatalogArtist) async throws -> [CatalogCollection] {
        try await SpotifyService.shared.artistAlbums(artist)
    }

    @MainActor func topTracks(of artist: CatalogArtist) async -> [CatalogTrack] {
        await SpotifyService.shared.artistTopTracks(artist)
    }
}
