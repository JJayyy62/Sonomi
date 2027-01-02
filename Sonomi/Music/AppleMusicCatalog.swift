import Foundation

/// Apple Music のカタログ（曲・アルバム・アーティスト・プレイリスト）を Apple Music API で引く
struct AppleMusicCatalog: Sendable {
    static let shared = AppleMusicCatalog()

    var api = AppleMusicAPI.shared

    /// Apple Music のアカウントの国のストア。まだ分からなければ、端末の地域（`AppleMusicService.updateStorefront`）
    static var storefront: String {
        UserDefaults.standard.string(forKey: storefrontKey) ?? (Locale.current.region?.identifier ?? "JP").lowercased()
    }
    static let storefrontKey = "appleMusicStorefront"
    /// 表示に使う言語
    static var language: String { Locale.current.language.languageCode?.identifier == "ja" ? "ja" : english }
    /// 英語表記（日本の曲ではローマ字）。Sonos が返す曲名はこの表記。日本のストアでも引ける
    static let english = "en-US"

    // MARK: 返事の形

    struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
        var data: [Item]
        var next: String?
    }

    struct Artwork: Decodable, Sendable {
        /// `…/{w}x{h}bb.jpg`
        var url: String?
        /// Apple Music が決めた背景色（`1a2b3c`）
        var bgColor: String?

        func url(side: Int) -> URL? {
            url.flatMap { URL(string: $0.replacingOccurrences(of: "{w}", with: "\(side)").replacingOccurrences(of: "{h}", with: "\(side)")) }
        }
    }

    /// 解説文。`<i>` などの書式が混ざることがある
    struct EditorialNotes: Decodable, Sendable {
        var short: String?
        var standard: String?
    }

    struct Song: Decodable, Sendable {
        struct Attributes: Decodable, Sendable {
            var name: String
            var artistName: String
            var albumName: String?
            var durationInMillis: Int?
            var isrc: String?
            var contentRating: String?
            var releaseDate: String?
            var trackNumber: Int?
            var artwork: Artwork?
            var url: String?

            var duration: Double? { durationInMillis.map { Double($0) / 1000 } }
            var isExplicit: Bool { contentRating == "explicit" }
        }
        struct Relationships: Decodable, Sendable {
            var albums: Page<Album>?
            var artists: Page<Artist>?
        }
        var id: String
        /// アルバムやプレイリストの曲目には、ミュージックビデオ（`music-videos`）が混ざることがある
        var type: String
        var attributes: Attributes?
        var relationships: Relationships?

        func track(albumID: String? = nil) -> CatalogTrack? {
            guard type == "songs", let attributes else { return nil }
            return CatalogTrack(service: .appleMusic, serviceID: id, title: attributes.name, artist: attributes.artistName,
                                album: attributes.albumName, albumID: albumID ?? relationships?.albums?.data.first?.id,
                                artworkURL: attributes.artwork?.url(side: 600), duration: attributes.duration,
                                number: attributes.trackNumber, explicit: attributes.isExplicit,
                                releaseDate: attributes.releaseDate)
        }
    }

    struct Album: Decodable, Sendable {
        struct Attributes: Decodable, Sendable {
            var name: String
            var artistName: String
            var genreNames: [String]?
            var releaseDate: String?
            var trackCount: Int?
            var contentRating: String?
            var artwork: Artwork?
            var editorialNotes: EditorialNotes?
            /// 対応している音質（"lossless", "dolby-atmos" など）。`extend=audioVariants` で頼んだときだけ入る
            var audioVariants: [String]?
        }
        struct Relationships: Decodable, Sendable { var artists: Page<Artist>? }
        /// `views` で頼んだときだけ入る
        struct Views: Decodable, Sendable {
            enum CodingKeys: String, CodingKey { case otherVersions = "other-versions" }
            var otherVersions: Page<Album>?
        }
        var id: String
        var attributes: Attributes?
        var relationships: Relationships?
        var views: Views?

        var collection: CatalogCollection? {
            guard let attributes else { return nil }
            return CatalogCollection(service: .appleMusic, kind: .album, serviceID: id, title: attributes.name,
                                     subtitle: attributes.artistName, artworkURL: attributes.artwork?.url(side: 600),
                                     detail: [attributes.genreNames?.first, attributes.releaseDate?.releaseYearText]
                                        .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                                     releaseDate: attributes.releaseDate, trackCount: attributes.trackCount,
                                     artworkColor: attributes.artwork?.bgColor)
        }
    }

    struct Artist: Decodable, Sendable {
        struct Attributes: Decodable, Sendable {
            var name: String
            var artwork: Artwork?
        }
        var id: String
        var attributes: Attributes?

        var artist: CatalogArtist? {
            attributes.map {
                CatalogArtist(service: .appleMusic, serviceID: id, name: $0.name, artworkURL: $0.artwork?.url(side: 600),
                              artworkColor: $0.artwork?.bgColor)
            }
        }
    }

    private struct Playlist: Decodable, Sendable {
        struct Attributes: Decodable, Sendable { var name: String; var curatorName: String?; var artwork: Artwork? }
        var id: String
        var attributes: Attributes?
    }

    private struct SearchResponse: Decodable {
        struct Results: Decodable { var songs: Page<Song>?; var albums: Page<Album>? }
        var results: Results
    }

    // MARK: 曲を探す

    /// 曲の検索（1 回に 25 件まで）
    func songs(matching term: String, language: String, offset: Int = 0) async throws -> Page<Song> {
        let found = try await api.get(SearchResponse.self, "catalog/\(Self.storefront)/search",
                                      ["term": term, "types": "songs", "limit": "25", "offset": "\(offset)", "l": language])
        return found.results.songs ?? Page(data: [])
    }

    func albums(matching term: String, language: String) async throws -> [Album] {
        try await api.get(SearchResponse.self, "catalog/\(Self.storefront)/search",
                          ["term": term, "types": "albums", "limit": "10", "l": language]).results.albums?.data ?? []
    }

    /// 曲。その ID の曲がストアに無ければ nil
    func song(_ id: String, language: String) async throws -> Song? {
        do {
            return try await api.get(Page<Song>.self, "catalog/\(Self.storefront)/songs/\(id)", ["l": language]).data.first
        } catch AppleMusicAPI.Failure.notFound {
            return nil
        }
    }

    /// ISRC の録音（1 回に 25 個まで）。同じ録音が入ったアルバムの数だけ返る
    func songs(isrcs: [String], language: String) async throws -> [Song] {
        try await api.get(Page<Song>.self, "catalog/\(Self.storefront)/songs",
                          ["filter[isrc]": isrcs.prefix(25).joined(separator: ","), "l": language]).data
    }

    func albumSongs(_ albumID: String, language: String = Self.language) async throws -> [Song] {
        try await all("catalog/\(Self.storefront)/albums/\(albumID)/tracks", ["l": language])
    }

    // MARK: 画面に出すもの

    func albumTracks(_ albumID: String) async throws -> [CatalogTrack] {
        try await albumSongs(albumID).compactMap { $0.track(albumID: albumID) }
    }

    /// アルバムの名前・アーティスト・ジャケットなどと、対応している音質
    func albumDetails(_ albumID: String) async throws -> CollectionDetails {
        let album = try await api.get(Page<Album>.self, "catalog/\(Self.storefront)/albums/\(albumID)",
                                      ["l": Self.language, "extend": "audioVariants"]).data.first
        guard let album, let collection = album.collection else { throw AppleMusicAPI.Failure.notFound }
        return CollectionDetails(collection: collection,
                                 badges: AudioQualityDetector.badges(traits: album.attributes?.audioVariants ?? []),
                                 notes: Self.plainNotes(album.attributes?.editorialNotes?.standard)
                                    ?? Self.plainNotes(album.attributes?.editorialNotes?.short))
    }

    /// 別バージョンと、アーティストのほかのアルバム。アーティストのほうだけ調べられなければ、別バージョンだけ返す
    func albumExtras(_ albumID: String) async throws -> AlbumExtras {
        let album = try await api.get(Page<Album>.self, "catalog/\(Self.storefront)/albums/\(albumID)",
                                      ["l": Self.language, "include": "artists", "views": "other-versions"]).data.first
        var extras = AlbumExtras(otherVersions: album?.views?.otherVersions?.data.compactMap(\.collection) ?? [],
                                 artist: album?.relationships?.artists?.data.first?.artist)
        if let artist = extras.artist, let albums = try? await artistAlbums(artist.serviceID) {
            let shown = Set(extras.otherVersions.map(\.serviceID) + [albumID])
            extras.moreByArtist = albums.filter { !shown.contains($0.serviceID) }.sorted(by: CatalogCollection.newestFirst)
        }
        return extras
    }

    /// 解説文の書式（`<i>` など）を除いた文字。空なら nil
    static func plainNotes(_ html: String?) -> String? {
        guard let html else { return nil }
        var text = html.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n").replacing(/<\/?[a-zA-Z][^>]*>/, with: "")
        // `&amp;` は最後に戻す（先に戻すと `&amp;lt;` が `<` になる）
        for (code, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                                  ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    func playlistDetails(_ playlistID: String) async throws -> CollectionDetails {
        let playlist = try await api.get(Page<Playlist>.self, "catalog/\(Self.storefront)/playlists/\(playlistID)",
                                         ["l": Self.language]).data.first
        guard let playlist, let attributes = playlist.attributes else { throw AppleMusicAPI.Failure.notFound }
        return CollectionDetails(collection: CatalogCollection(
            service: .appleMusic, kind: .playlist, serviceID: playlist.id, title: attributes.name,
            subtitle: attributes.curatorName ?? "", artworkURL: attributes.artwork?.url(side: 600),
            artworkColor: attributes.artwork?.bgColor))
    }

    func playlistTracks(_ playlistID: String) async throws -> [CatalogTrack] {
        let songs: [Song] = try await all("catalog/\(Self.storefront)/playlists/\(playlistID)/tracks", ["l": Self.language])
        return songs.compactMap { $0.track() }
    }

    func artistAlbums(_ artistID: String) async throws -> [CatalogCollection] {
        let albums: [Album] = try await all("catalog/\(Self.storefront)/artists/\(artistID)/albums", ["l": Self.language])
        return albums.compactMap(\.collection)
    }

    /// 人気の曲を、人気の順に 100 位まで。順番は Apple が決めたもの（資料では「その国のストアでの人気」）で、並べ替えずに使う。
    /// 2027-01-01 に 3 組のアーティストで Spotify の 1 日の再生回数と比べ、上位の顔ぶれがほぼ同じだった。
    /// 再生回数そのものは、API では分からない
    func topSongs(_ artistID: String) async throws -> [CatalogTrack] {
        try await api.get(Page<Song>.self, "catalog/\(Self.storefront)/artists/\(artistID)/view/top-songs",
                          ["l": Self.language, "limit": "100"]).data.compactMap { $0.track() }
    }

    /// 曲が入っているアルバム
    func album(ofSong songID: String) async throws -> CatalogCollection {
        let song = try await api.get(Page<Song>.self, "catalog/\(Self.storefront)/songs/\(songID)",
                                     ["l": Self.language, "include": "albums"]).data.first
        guard let album = song?.relationships?.albums?.data.first?.collection else { throw AppleMusicAPI.Failure.notFound }
        return album
    }

    func artist(_ artistID: String) async throws -> CatalogArtist {
        let artist = try await api.get(Page<Artist>.self, "catalog/\(Self.storefront)/artists/\(artistID)", ["l": Self.language])
            .data.first?.artist
        guard let artist else { throw AppleMusicAPI.Failure.notFound }
        return artist
    }

    /// 曲のアーティスト（共演では、最初に書かれているアーティスト）
    func artist(ofSong songID: String) async throws -> CatalogArtist {
        let song = try await api.get(Page<Song>.self, "catalog/\(Self.storefront)/songs/\(songID)",
                                     ["l": Self.language, "include": "artists"]).data.first
        guard let artist = song?.relationships?.artists?.data.first?.artist else { throw AppleMusicAPI.Failure.notFound }
        return artist
    }

    func artist(ofAlbum albumID: String) async throws -> CatalogArtist {
        let album = try await api.get(Page<Album>.self, "catalog/\(Self.storefront)/albums/\(albumID)",
                                      ["l": Self.language, "include": "artists"]).data.first
        guard let artist = album?.relationships?.artists?.data.first?.artist else { throw AppleMusicAPI.Failure.notFound }
        return artist
    }

    /// アーティストの写真。登録されていなければ nil
    func artistPhoto(_ artistID: String) async throws -> ArtistPhotos.Photo? {
        let artist = try await api.get(Page<Artist>.self, "catalog/\(Self.storefront)/artists/\(artistID)", ["l": Self.language])
            .data.first?.artist
        return artist?.artworkURL.map { ArtistPhotos.Photo(url: $0, color: artist?.artworkColor) }
    }

    /// 共有リンクの指す曲・アルバム・プレイリストの名前・画像・Explicit（E マーク）か
    /// - Parameter storefront: リンクの国（端末の地域のストアには無いことがあるため）
    func summary(of content: ServiceContent, storefront: String) async throws -> (title: String, artworkURL: URL?, explicit: Bool) {
        let path = "catalog/\(storefront)/"
        let query = ["l": Self.language]
        switch content.kind {
        case .track:
            if let song = try await api.get(Page<Song>.self, path + "songs/\(content.id)", query).data.first?.attributes {
                return (song.name, song.artwork?.url(side: 600), song.isExplicit)
            }
        case .album:
            if let album = try await api.get(Page<Album>.self, path + "albums/\(content.id)", query).data.first?.attributes {
                return (album.name, album.artwork?.url(side: 600), album.contentRating == "explicit")
            }
        case .playlist:
            if let list = try await api.get(Page<Playlist>.self, path + "playlists/\(content.id)", query).data.first?.attributes {
                return (list.name, list.artwork?.url(side: 600), false)
            }
        }
        throw AppleMusicAPI.Failure.notFound
    }

    /// 一覧を最後まで読む（1 回に 100 件）
    private func all<Item: Decodable & Sendable>(_ path: String, _ query: [String: String]) async throws -> [Item] {
        var items: [Item] = []
        while true {
            let page = try await api.get(Page<Item>.self, path,
                                         query.merging(["limit": "100", "offset": "\(items.count)"]) { a, _ in a })
            items += page.data
            if page.next == nil || page.data.isEmpty { return items }
        }
    }
}
