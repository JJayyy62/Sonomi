import Foundation
import Observation

/// 検索から再生した曲と、開いたアーティスト・アルバムの履歴（新しい順）。Apple Music・Spotify・ライブラリで共通
@MainActor @Observable
final class SearchHistory {
    enum Item: Hashable, Codable, Identifiable, Sendable {
        case song(CatalogTrack)
        case artist(CatalogArtist)
        case album(CatalogCollection)
        /// Sonos のミュージックライブラリの曲・アーティスト・アルバム
        case library(DIDLItem)

        var id: String {
            switch self {
            case .song(let track): return "song-\(track.id)"
            case .artist(let artist): return "artist-\(artist.id)"
            case .album(let album): return "album-\(album.id)"
            case .library(let item): return "library-\(item.id)"
            }
        }
    }

    private(set) var items: [Item]

    private static let key = "searchHistory"
    private static let limit = 20
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    /// 一番上に入れる。前にもあった項目は上に移す
    func add(_ item: Item) {
        save(Array(([item] + items.filter { $0.id != item.id }).prefix(Self.limit)))
    }

    func remove(_ item: Item) {
        save(items.filter { $0.id != item.id })
    }

    func clear() {
        save([])
    }

    private func save(_ items: [Item]) {
        self.items = items
        defaults.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }
}
