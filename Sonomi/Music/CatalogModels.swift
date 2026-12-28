import Foundation

/// サービスをまたいで使う、棚や検索結果のアルバム／プレイリスト
struct CatalogCollection: Identifiable, Hashable, Codable, Sendable {
    var service: StreamingService
    var kind: ServiceContent.Kind
    var serviceID: String
    var title: String
    var subtitle: String
    var artworkURL: URL?
    var detail: String?

    var id: String { "\(service.rawValue)-\(kind.rawValue)-\(serviceID)" }
    var content: ServiceContent { ServiceContent(service: service, kind: kind, id: serviceID, title: title) }
}

/// サービスをまたいで使う曲
struct CatalogTrack: Identifiable, Hashable, Codable, Sendable {
    var service: StreamingService
    var serviceID: String
    var title: String
    var artist: String
    var album: String?
    var albumID: String?
    var artworkURL: URL?
    var duration: Double?
    var number: Int?
    /// Explicit（E マーク）の曲
    var explicit = false

    var id: String { "\(service.rawValue)-\(serviceID)" }
    var content: ServiceContent { .song(service, id: serviceID, title: title) }
}

extension CatalogTrack {
    /// MusicKit の曲。ライブラリの曲の ID（"i."）はカタログで使えないので、ID なしとして扱う
    static func appleMusic(id: String, title: String, artist: String, album: String?, duration: Double?) -> CatalogTrack {
        CatalogTrack(service: .appleMusic, serviceID: !id.isEmpty && id.allSatisfy(\.isNumber) ? id : "",
                     title: title, artist: artist, album: album, duration: duration)
    }

    /// Sonos の一覧・お気に入りの曲。音楽サービスの曲でなければ nil（ラジオ・アルバム・自分の音楽ファイルなど）
    init?(_ item: DIDLItem) {
        guard !item.isContainer, let uri = item.resURI, !uri.hasPrefix("x-rincon-cpcontainer:"),
              !SonosStore.isStreamURI(uri), let service = StreamingService.detect(in: uri) else { return nil }
        self.init(service: service, serviceID: CatalogSong(uri: uri, liveObjectID: nil)?.id ?? "",
                  title: item.title, artist: item.artist ?? "", album: item.album, duration: item.durationSeconds)
    }
}

struct CatalogArtist: Identifiable, Hashable, Codable, Sendable {
    var service: StreamingService
    var serviceID: String
    var name: String
    var artworkURL: URL?

    var id: String { "\(service.rawValue)-\(serviceID)" }
}

struct CatalogShelf: Identifiable, Sendable {
    var id: String { "\(service.rawValue)-\(title)" }
    var service: StreamingService
    var title: String
    var items: [CatalogCollection]
}

struct CatalogSearchResults: Sendable {
    var tracks: [CatalogTrack] = []
    var albums: [CatalogCollection] = []
    var playlists: [CatalogCollection] = []
    var artists: [CatalogArtist] = []

    var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && playlists.isEmpty && artists.isEmpty }
}
