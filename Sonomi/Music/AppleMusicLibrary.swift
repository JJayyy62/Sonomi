import Foundation
import Observation

/// ライブラリに追加したり、お気に入りにしたりできるもの。
/// Apple Music のカタログの ID が分かる曲・アルバム・プレイリストだけ（自分のライブラリにだけあるものと、ほかのサービスのものは nil）
struct CatalogItem: Hashable, Sendable {
    let kind: ServiceContent.Kind
    let id: String

    init?(_ content: ServiceContent) {
        let id = content.catalogID ?? content.id
        guard content.service == .appleMusic, !id.isEmpty else { return nil }
        switch content.kind {
        case .track, .album: guard id.allSatisfy(\.isNumber) else { return nil }
        case .playlist: guard id.hasPrefix("pl.") else { return nil }
        }
        kind = content.kind
        self.id = id
    }

    /// Apple Music API での種類の名前
    fileprivate static func type(of kind: ServiceContent.Kind) -> String {
        switch kind {
        case .track: "songs"
        case .album: "albums"
        case .playlist: "playlists"
        }
    }

    fileprivate var type: String { Self.type(of: kind) }
}

/// Apple Music のライブラリへの追加、お気に入り、プレイリストへの追加。
///
/// API に手段がないので、ライブラリからの削除とお気に入りの取り消しはできない
@MainActor @Observable
final class AppleMusicLibrary {
    static let shared = AppleMusicLibrary()

    /// もう追加してあるか。nil は分からない
    struct State: Equatable {
        var inLibrary: Bool?
        var isFavorite: Bool?
    }

    /// 追加できるたびに増える（感触を返すため）
    private(set) var additions = 0
    private var states: [CatalogItem: State] = [:]
    @ObservationIgnored private var asked: [CatalogItem: Date] = [:]
    /// このアプリで追加した時刻。Apple 側に反映されるまでの間、問い合わせの返事より優先する
    @ObservationIgnored private var added: [CatalogItem: Date] = [:]
    @ObservationIgnored private var favorited: [CatalogItem: Date] = [:]
    @ObservationIgnored private var waiting: Set<CatalogItem> = []
    @ObservationIgnored private var gatheringTask: Task<Void, Never>?
    @ObservationIgnored private let api: AppleMusicAPI
    @ObservationIgnored private let gathering: Duration

    /// 調べた状態を使い回す時間。ミュージックアプリで変えたことも、この時間がたてば反映される
    private static let lifetime: TimeInterval = 300

    /// - Parameter gathering: 一覧の行がそろうのを待って、まとめて 1 回で問い合わせるための時間
    init(api: AppleMusicAPI = .shared, gathering: Duration = .milliseconds(150)) {
        self.api = api
        self.gathering = gathering
    }

    func state(of item: CatalogItem) -> State { states[item] ?? State() }

    // MARK: 状態を調べる

    /// もう追加してあるかを調べる。調べられなくても、追加の操作はできるので、失敗は知らせない
    func refresh(_ item: CatalogItem) async {
        guard !isRecent(asked[item]) else { return }
        waiting.insert(item)
        if gatheringTask == nil {
            gatheringTask = Task {
                try? await Task.sleep(for: gathering)
                let items = waiting
                waiting = []
                gatheringTask = nil
                for item in items { asked[item] = Date() }
                for (kind, items) in Dictionary(grouping: items, by: \.kind) {
                    for start in stride(from: 0, to: items.count, by: 50) {
                        await load(Array(items[start..<min(start + 50, items.count)]), kind: kind)
                    }
                }
            }
        }
        await gatheringTask?.value
    }

    private struct Answer: Decodable {
        struct Item: Decodable {
            struct Attributes: Decodable { var inFavorites: Bool? }
            struct Relationships: Decodable {
                struct Library: Decodable {
                    struct Entry: Decodable { var id: String }
                    var data: [Entry]?
                }
                var library: Library?
            }
            var id: String
            var attributes: Attributes?
            var relationships: Relationships?
        }
        var data: [Item]
    }

    private func load(_ items: [CatalogItem], kind: ServiceContent.Kind) async {
        do {
            let answer = try await api.get(
                Answer.self, "catalog/\(AppleMusicCatalog.storefront)/\(CatalogItem.type(of: kind))",
                ["ids": items.map(\.id).joined(separator: ","), "include": "library", "extend": "inFavorites"])
            let found = Dictionary(answer.data.map { ($0.id, $0) }) { first, _ in first }
            for item in items {
                guard let answer = found[item.id] else { continue }
                states[item] = State(
                    inLibrary: isRecent(added[item]) ? true : answer.relationships?.library?.data.map { !$0.isEmpty },
                    isFavorite: isRecent(favorited[item]) ? true : answer.attributes?.inFavorites)
            }
        } catch AppleMusicAPI.Failure.notAuthorized {
            // 許可されたら、すぐに調べられるようにする
            for item in items { asked[item] = nil }
        } catch {}
    }

    private func isRecent(_ date: Date?) -> Bool {
        date.map { Date().timeIntervalSince($0) < Self.lifetime } ?? false
    }

    // MARK: 追加する

    func addToLibrary(_ item: CatalogItem) async throws {
        try await api.post("me/library", ["ids[\(item.type)]": item.id])
        added[item] = Date()
        states[item, default: State()].inLibrary = true
        additions += 1
    }

    func favorite(_ item: CatalogItem) async throws {
        try await api.post("me/favorites", ["ids[\(item.type)]": item.id])
        favorited[item] = Date()
        states[item, default: State()].isFavorite = true
        additions += 1
    }

    // MARK: プレイリスト

    private struct Tracks: Encodable {
        struct Track: Encodable { var id: String; var type = "songs" }
        var data: [Track]

        init(_ songIDs: [String]) { data = songIDs.map { Track(id: $0) } }
    }

    private struct NewPlaylist: Encodable {
        struct Attributes: Encodable { var name: String }
        struct Relationships: Encodable { var tracks: Tracks }
        var attributes: Attributes
        var relationships: Relationships
    }

    /// 曲を足せる、自分のプレイリスト
    func editablePlaylists() async throws -> [CatalogCollection] {
        struct Playlist: Decodable, Sendable {
            struct Attributes: Decodable, Sendable { var name: String; var canEdit: Bool?; var artwork: AppleMusicCatalog.Artwork? }
            var id: String
            var attributes: Attributes?
        }
        var playlists: [Playlist] = []
        while true {
            let page = try await api.get(AppleMusicCatalog.Page<Playlist>.self, "me/library/playlists",
                                         ["limit": "100", "offset": "\(playlists.count)"])
            playlists += page.data
            if page.next == nil || page.data.isEmpty { break }
        }
        return playlists.compactMap { playlist in
            guard let attributes = playlist.attributes, attributes.canEdit == true else { return nil }
            return CatalogCollection(service: .appleMusic, kind: .playlist, serviceID: playlist.id, title: attributes.name,
                                     subtitle: "", artworkURL: attributes.artwork?.url(side: 400))
        }
    }

    /// プレイリストの最後に曲を足す
    func add(songIDs: [String], toPlaylist playlistID: String) async throws {
        try await api.post("me/library/playlists/\(playlistID)/tracks", body: Tracks(songIDs))
        additions += 1
    }

    func createPlaylist(named name: String, songIDs: [String]) async throws {
        try await api.post("me/library/playlists",
                           body: NewPlaylist(attributes: .init(name: name), relationships: .init(tracks: Tracks(songIDs))))
        additions += 1
    }
}
