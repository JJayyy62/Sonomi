import Foundation

/// Apple の公開検索API（iTunes Search API）による Apple Music カタログ検索
///
/// MusicKit のカタログ検索には開発者トークン（MusicKit を有効にした App ID での署名）が必要なため、
/// それが使えない環境でも検索・アルバムの曲一覧を出せるようにする。ここで得られる曲ID・アルバムIDは
/// Apple Music のカタログIDと同じなので、そのまま Sonos で再生できる。プレイリストは検索できない。
enum ITunesCatalog {
    private static var country: String {
        (Locale.current.region?.identifier ?? "JP").lowercased()
    }

    private static var language: String {
        Locale.current.language.languageCode?.identifier == "ja" ? "ja_jp" : "en_us"
    }

    static func search(_ term: String) async throws -> CatalogSearchResults {
        async let songs = request("search", ["term": term, "entity": "song", "limit": "25"])
        async let albums = request("search", ["term": term, "entity": "album", "limit": "20"])
        async let artists = request("search", ["term": term, "entity": "musicArtist", "limit": "10"])
        let songItems = try await songs
        let albumItems = try await albums
        let artistItems = try await artists

        var result = CatalogSearchResults(
            tracks: songItems.compactMap(\.track),
            albums: albumItems.compactMap(\.album),
            playlists: [],
            artists: await localizedArtists(artistItems.compactMap(\.artist), from: songItems + albumItems))

        // この検索は Explicit（E マーク）の曲・アルバムを返さない。アーティストのアルバム一覧と曲目には含まれるので、
        // 検索に出てきた上位のアーティストについて、検索語に合う Explicit の曲・アルバムを足す
        let explicit = await explicitMatches(term: term,
                                             artistIDs: topArtistIDs(term: term, songs: songItems,
                                                                     others: artistItems + albumItems))
        let knownTracks = Set(result.tracks.map(\.serviceID))
        let knownAlbums = Set(result.albums.map(\.serviceID))
        result.tracks = explicit.tracks.filter { !knownTracks.contains($0.serviceID) } + result.tracks
        result.albums = explicit.albums.filter { !knownAlbums.contains($0.serviceID) } + result.albums
        return result
    }

    /// アーティスト名を、端末の言語（日本語）の表記にする。
    ///
    /// Apple のカタログでは、日本のアーティストでもアーティスト自体の名前はローマ字で登録されていることがある
    /// （例：神聖かまってちゃん は日本のストアでも "Shinsei Kamattechan"）。一方、そのアーティストの曲やアルバムに付いている
    /// アーティスト名は日本語になっているので、そちらの表記を使う。
    /// - 同じ検索結果の曲・アルバムから、そのアーティストの名前で一番多いものを使う（共演名に引っぱられないため）
    /// - 検索結果に曲・アルバムがないアーティストは、曲を数曲だけまとめて引いて調べる
    /// - ローマ字（英数字だけ）の名前を、日本語を含む名前に置き換えるときだけ変える（英語の正式名を勝手に変えないため）
    private static func localizedArtists(_ artists: [CatalogArtist], from items: [Item]) async -> [CatalogArtist] {
        guard language == "ja_jp" else { return artists }
        let needsName = artists.filter { $0.name.unicodeScalars.allSatisfy(\.isASCII) }
        guard !needsName.isEmpty else { return artists }

        var namesByArtist: [String: [String]] = [:]
        func collect(_ items: [Item]) {
            for item in items {
                guard let id = item.artistId, let name = item.artistName else { continue }
                namesByArtist[String(id), default: []].append(name)
            }
        }
        collect(items)
        let missing = needsName.map(\.serviceID).filter { namesByArtist[$0] == nil }
        if !missing.isEmpty,
           let songs = try? await request("lookup", ["id": missing.prefix(10).joined(separator: ","),
                                                     "entity": "song", "limit": "5"]) {
            collect(songs.filter { $0.wrapperType == "track" })
        }

        return artists.map { artist in
            guard artist.name.unicodeScalars.allSatisfy(\.isASCII),
                  let names = namesByArtist[artist.serviceID] else { return artist }
            // 共演の表記（「A & B」「A×B」「feat.」など）は除き、単独の名前だけから選ぶ
            var counts: [String: Int] = [:]
            for name in names where !isCollaboration(name) { counts[name, default: 0] += 1 }
            guard let best = counts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key.count > $1.key.count) })?.key,
                  !best.unicodeScalars.allSatisfy(\.isASCII) else { return artist }
            var localized = artist
            localized.name = best
            return localized
        }
    }

    private static func isCollaboration(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return [" & ", "×", " x ", "feat", "ft.", ", ", "、", " / ", "+", " and ", " with "]
            .contains { lowered.contains($0) }
    }

    /// Explicit の曲を探すアーティスト（最大 3 人）。
    /// 曲名が検索語に合う曲のアーティストを優先し（例: "STAY" の The Kid LAROI）、残りは検索結果に多く出てくる順
    private static func topArtistIDs(term: String, songs: [Item], others: [Item]) -> [Int] {
        let words = normalizedWords(term)
        var ordered: [Int] = []
        func add(_ id: Int?) { if let id, !ordered.contains(id) { ordered.append(id) } }
        for song in songs where words.contains(where: { normalize(song.trackName ?? "").contains($0) }) {
            add(song.artistId)
        }
        var counts: [Int: Int] = [:]
        for id in (songs + others).compactMap(\.artistId) { counts[id, default: 0] += 1 }
        for id in counts.keys.sorted(by: { counts[$0, default: 0] > counts[$1, default: 0] }) { add(id) }
        return Array(ordered.prefix(3))
    }

    /// アーティストのアルバム（Explicit を含む）と、その曲目から、検索語に合う Explicit のものを探す
    private static func explicitMatches(term: String, artistIDs: [Int]) async -> (tracks: [CatalogTrack], albums: [CatalogCollection]) {
        guard !artistIDs.isEmpty else { return ([], []) }
        let words = normalizedWords(term)
        guard !words.isEmpty else { return ([], []) }
        // 日本のストアはアーティスト名がカタカナになる（ジャスティン・ビーバー）ので、英語表記も照合に使う。
        // アーティスト ID はどのストアでも同じなので、米国のストアで英語名を引く
        var englishName: [Int: String] = [:]
        for artist in (try? await request("lookup", ["id": artistIDs.map(String.init).joined(separator: ","),
                                                     "country": "us"])) ?? [] {
            if let id = artist.artistId, let name = artist.artistName { englishName[id] = name }
        }
        let allEnglishNames = englishName.values.joined(separator: " ")
        func matches(_ item: Item, name: String?) -> Bool {
            let nameOnly = normalize(name ?? "")
            let ownArtist = normalize((item.artistName ?? "") + " " + (item.artistId.flatMap { englishName[$0] } ?? ""))
            // 曲名（アルバム名）に検索語が入っている：残りの語は、このアーティストか、選んだアーティストの英語名にあればよい
            //   例: "STAY Justin Bieber" → 曲名 STAY、Justin Bieber は英語名で照合
            if words.contains(where: { nameOnly.contains($0) }) {
                let haystack = nameOnly + " " + ownArtist + " " + normalize(allEnglishNames)
                return words.allSatisfy { haystack.contains($0) }
            }
            // アーティスト名だけで検索したとき（例: "Peterparker69"）は、そのアーティスト自身の曲だけを出す
            return words.allSatisfy { ownArtist.contains($0) }
        }

        guard let albums = try? await request("lookup", ["id": artistIDs.map(String.init).joined(separator: ","),
                                                          "entity": "album", "limit": "200"]) else { return ([], []) }
        let albumItems = albums.filter { $0.wrapperType == "collection" }
        let explicitAlbums = albumItems.filter { $0.collectionExplicitness == "explicit" }
        let matchedAlbums = explicitAlbums.filter { matches($0, name: $0.collectionName) }.compactMap(\.album)

        // 曲目は Explicit のアルバムだけ見ればよい（それ以外の曲は通常の検索に出る）
        let ids = explicitAlbums.compactMap(\.collectionId).prefix(40).map(String.init).joined(separator: ",")
        guard !ids.isEmpty else { return ([], matchedAlbums) }
        guard let tracks = try? await request("lookup", ["id": ids, "entity": "song", "limit": "200"])
        else { return ([], matchedAlbums) }
        var seen = Set<String>()
        let matchedTracks = tracks
            .filter { $0.trackExplicitness == "explicit" && matches($0, name: $0.trackName) }
            .compactMap(\.track)
            .filter { seen.insert($0.title.lowercased()).inserted }
        return (Array(matchedTracks.prefix(10)), Array(matchedAlbums.prefix(10)))
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined()
    }

    private static func normalizedWords(_ text: String) -> [String] {
        normalize(text).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static func albumTracks(_ albumID: String) async throws -> [CatalogTrack] {
        let results = try await request("lookup", ["id": albumID, "entity": "song", "limit": "200"])
        return results.compactMap(\.track)
    }

    static func artistAlbums(_ artistID: String) async throws -> [CatalogCollection] {
        let results = try await request("lookup", ["id": artistID, "entity": "album", "limit": "100"])
        return results.compactMap(\.album)
    }

    static func artistSongs(_ artistID: String) async -> [CatalogTrack] {
        let results = try? await request("lookup", ["id": artistID, "entity": "song", "limit": "15"])
        return results?.compactMap(\.track) ?? []
    }

    /// 曲が入っているアルバム
    static func album(ofSong songID: String) async throws -> CatalogCollection {
        guard let song = try await request("lookup", ["id": songID]).first(where: { $0.kind == "song" }),
              let albumID = song.collectionId,
              let album = try await request("lookup", ["id": String(albumID)]).lazy.compactMap(\.album).first
        else { throw URLError(.resourceUnavailable) }
        return album
    }

    /// 指定した国のストアでの、曲が入っているアルバムの名前
    static func albumName(ofSong songID: String, country: String) async throws -> String? {
        try await request("lookup", ["id": songID, "country": country, "lang": "en_us"]).first { $0.kind == "song" }?.collectionName
    }

    /// 曲・アルバムのアーティスト（共演では、最初に書かれているアーティスト）
    static func artist(ofSongOrAlbum id: String) async throws -> CatalogArtist {
        guard let item = try await request("lookup", ["id": id]).first,
              let artistID = item.artistId,
              let artist = try await request("lookup", ["id": String(artistID)]).lazy.compactMap(\.artist).first
        else { throw URLError(.resourceUnavailable) }
        // 共演の表記しか手元にないときは、ほかの曲から単独の名前を調べさせる
        let known = item.artistName.map(isCollaboration) == true ? [] : [item]
        return await localizedArtists([artist], from: known).first ?? artist
    }

    // MARK: - Request

    private struct Response: Decodable { let results: [Item] }

    private struct Item: Decodable {
        let wrapperType: String?
        let kind: String?
        let trackId: Int?
        let trackExplicitness: String?
        let collectionExplicitness: String?
        let trackName: String?
        let collectionId: Int?
        let collectionName: String?
        let artistId: Int?
        let artistName: String?
        let artworkUrl100: String?
        let trackTimeMillis: Int?
        let trackNumber: Int?
        let releaseDate: String?
        let trackCount: Int?
        let primaryGenreName: String?

        /// 100x100 の画像URLを大きいサイズに差し替える
        var artwork: URL? {
            artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "600x600bb")) }
        }

        var track: CatalogTrack? {
            guard wrapperType == "track", kind == "song", let trackId, let trackName else { return nil }
            return CatalogTrack(service: .appleMusic, serviceID: String(trackId), title: trackName,
                                artist: artistName ?? "", album: collectionName,
                                albumID: collectionId.map(String.init), artworkURL: artwork,
                                duration: trackTimeMillis.map { Double($0) / 1000 }, number: trackNumber,
                                explicit: trackExplicitness == "explicit", releaseDate: releaseDate.map { String($0.prefix(10)) })
        }

        var album: CatalogCollection? {
            guard wrapperType == "collection", let collectionId, let collectionName else { return nil }
            return CatalogCollection(service: .appleMusic, kind: .album, serviceID: String(collectionId),
                                     title: collectionName, subtitle: artistName ?? "", artworkURL: artwork,
                                     detail: [primaryGenreName, releaseDate?.releaseYearText]
                                        .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                                     releaseDate: releaseDate.map { String($0.prefix(10)) }, trackCount: trackCount)
        }

        var artist: CatalogArtist? {
            guard wrapperType == "artist", let artistId, let artistName else { return nil }
            return CatalogArtist(service: .appleMusic, serviceID: String(artistId), name: artistName, artworkURL: nil)
        }
    }

    private static func request(_ path: String, _ query: [String: String]) async throws -> [Item] {
        var components = URLComponents(string: "https://itunes.apple.com/\(path)")!
        components.queryItems = (query.merging(["country": country, "lang": language, "media": "music"]) { a, _ in a })
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Response.self, from: data).results
    }
}
