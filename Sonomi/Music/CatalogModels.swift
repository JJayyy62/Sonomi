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
    /// 発売日（`2026-10-08`。サービスによっては年だけのこともある）
    var releaseDate: String?
    var trackCount: Int?
    /// 自分のライブラリのアルバムの、カタログでの ID。`serviceID` はライブラリの ID（l.）で、追加した曲だけを指す
    var catalogID: String?
    /// サービスが決めた、ジャケットの背景色（`1a2b3c`）。Apple Music のカタログのものだけにある
    var artworkColor: String?

    var id: String { "\(service.rawValue)-\(kind.rawValue)-\(serviceID)" }
    var content: ServiceContent { ServiceContent(service: service, kind: kind, id: serviceID, title: title, catalogID: catalogID) }

    /// シングルか EP か。Apple Music は題名の終わりに、Spotify は説明の頭に付く
    var isSingleOrEP: Bool {
        title.hasSuffix(" - Single") || title.hasSuffix(" - EP") || detail?.hasPrefix("シングル") == true
    }

    /// 新しい順（発売日が分からないものは最後）
    static func newestFirst(_ a: CatalogCollection, _ b: CatalogCollection) -> Bool {
        (a.releaseDate ?? "") > (b.releaseDate ?? "")
    }
}

/// アルバム・プレイリストのページの上に出す、サービスに聞いた正しい名前・画像・音質
struct CollectionDetails: Sendable {
    var collection: CatalogCollection
    var badges: [AudioQuality.Badge] = []
    /// 解説文
    var notes: String?
}

/// アルバムのページの、曲の下に並べるもの
struct AlbumExtras: Sendable {
    /// 同じアルバムの別バージョン（デラックス版など）
    var otherVersions: [CatalogCollection] = []
    /// アルバムのアーティスト（共演では、最初に書かれているアーティスト）
    var artist: CatalogArtist?
    /// そのアーティストのほかのアルバム。このアルバムと別バージョンは除き、新しい順
    var moreByArtist: [CatalogCollection] = []
}

extension [CatalogCollection] {
    /// いちばん新しいアルバム。発売日が分からないものは数えない
    var latestRelease: CatalogCollection? {
        filter { $0.releaseDate != nil }.max { ($0.releaseDate ?? "") < ($1.releaseDate ?? "") }
    }
}

extension String {
    /// 発売日「2026-10-08」を「2026年10月8日」に。年や月までしか分からないときは、分かるところまで
    var releaseDateText: String {
        zip(split(separator: "-").compactMap { Int($0) }, ["年", "月", "日"]).map { "\($0)\($1)" }.joined()
    }

    /// 発売日の年だけ（「2026年」）
    var releaseYearText: String? { String(prefix(4)).releaseDateText.nilIfEmpty }
}

extension URL {
    /// Apple の画像サーバーの画像を、指定した大きさの正方形にしたもの。ほかの画像はそのまま
    func appleArtwork(side: Int) -> URL {
        guard host()?.hasSuffix("mzstatic.com") == true else { return self }
        let resized = absoluteString.replacing(/\/\d+x\d+([a-z]*\.[a-z]+)$/) { "/\(side)x\(side)\($0.output.1)" }
        return URL(string: resized) ?? self
    }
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
    var releaseDate: String?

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
    /// サービスが決めた、写真の背景色（`1a2b3c`）
    var artworkColor: String?

    var id: String { "\(service.rawValue)-\(serviceID)" }
}

struct CatalogShelf: Identifiable, Sendable {
    /// おすすめには、同じ名前の棚が並ぶことがある
    var id: String { "\(service.rawValue)-\(title)-\(items.first?.id ?? "")" }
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
