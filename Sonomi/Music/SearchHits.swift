import Foundation

/// 検索結果の 1 件。サービスやライブラリをまたいで、同じ行で見せる
struct SearchHit: Identifiable {
    enum Item {
        case song(CatalogTrack)
        case artist(CatalogArtist, AppRoute)
        case album(CatalogCollection, AppRoute)
        case playlist(CatalogCollection, AppRoute)
        /// Sonos のミュージックライブラリの曲・アーティスト・アルバム
        case library(DIDLItem, SearchHits.Kind)
    }

    let item: Item

    var id: String {
        switch item {
        case .song(let track): "song-\(track.id)"
        case .artist(let artist, _): "artist-\(artist.id)"
        case .album(let album, _): "album-\(album.id)"
        case .playlist(let playlist, _): "playlist-\(playlist.id)"
        case .library(let item, _): "library-\(item.id)"
        }
    }

    var kind: SearchHits.Kind {
        switch item {
        case .song: .songs
        case .artist: .artists
        case .album: .albums
        case .playlist: .playlists
        case .library(_, let kind): kind
        }
    }

    var title: String {
        switch item {
        case .song(let track): track.title
        case .artist(let artist, _): artist.name
        case .album(let collection, _), .playlist(let collection, _): collection.title
        case .library(let item, _): item.title
        }
    }
}

/// 検索結果。種類ごとの一覧と、種類を混ぜた「上位の検索結果」
struct SearchHits {
    enum Kind: String, CaseIterable, Identifiable {
        case top, artists, albums, songs, playlists
        var id: String { rawValue }

        var title: String {
            switch self {
            case .top: "上位の検索結果"
            case .artists: "アーティスト"
            case .albums: "アルバム"
            case .songs: "曲"
            case .playlists: "プレイリスト"
            }
        }

        /// 絞り込みに出す種類。ミュージックライブラリ（nil）では、プレイリストは探せない
        static func filters(for service: StreamingService?) -> [Kind] {
            service == nil ? allCases.filter { $0 != .playlists } : allCases
        }
    }

    private var top: [SearchHit] = []
    private var byKind: [Kind: [SearchHit]] = [:]
    /// プレイリストを探せない検索（公開検索 API）で得た結果か
    var lacksPlaylists = false

    init() {}

    /// - Parameter top: サービスが決めた「上位の検索結果」。なければ、ここで種類を混ぜて作る
    init(songs: [SearchHit], artists: [SearchHit], albums: [SearchHit], playlists: [SearchHit] = [],
         top: [SearchHit] = [], term: String) {
        byKind = [.songs: songs, .artists: artists, .albums: albums, .playlists: playlists]
        self.top = top.isEmpty ? Self.mixed(songs: songs, artists: artists, albums: albums, playlists: playlists, term: term) : top
    }

    init(_ found: CatalogSearchResults, term: String) {
        self.init(songs: found.tracks.map { SearchHit(item: .song($0)) },
                  artists: found.artists.map { SearchHit(item: .artist($0, .catalogArtist($0))) },
                  albums: found.albums.map { SearchHit(item: .album($0, .collection($0))) },
                  playlists: found.playlists.map { SearchHit(item: .playlist($0, .collection($0))) },
                  term: term)
    }

    var isEmpty: Bool { byKind.values.allSatisfy(\.isEmpty) }

    func list(_ kind: Kind) -> [SearchHit] { kind == .top ? top : byKind[kind] ?? [] }

    /// 検索語とちょうど同じ名前のもの（曲、アーティスト、アルバムの順に探す）を先頭にし、
    /// 残りは種類が偏らないよう、曲 2 件・ほかの種類 1 件ずつを、サービスが返した順に並べる
    private static func mixed(songs: [SearchHit], artists: [SearchHit], albums: [SearchHit], playlists: [SearchHit],
                              term: String) -> [SearchHit] {
        func key(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespaces)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }
        let wanted = key(term)
        var result = (songs + artists + albums).first { key($0.title) == wanted }.map { [$0] } ?? []
        var seen = Set(result.map(\.id))
        var rests = [(songs[...], 2), (artists[...], 1), (albums[...], 1), (playlists[...], 1)]
        while rests.contains(where: { !$0.0.isEmpty }) {
            for index in rests.indices {
                var taken = 0
                while taken < rests[index].1, let hit = rests[index].0.popFirst() {
                    if seen.insert(hit.id).inserted { result.append(hit); taken += 1 }
                }
            }
        }
        return Array(result.prefix(20))
    }
}
