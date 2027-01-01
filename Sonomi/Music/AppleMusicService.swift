import Foundation
import MusicKit
import Observation

@Observable @MainActor
final class AppleMusicService {
    static let shared = AppleMusicService()

    private(set) var status: MusicAuthorization.Status
    var isAuthorized: Bool { status == .authorized }

    /// Apple Music API（開発者トークンが必要）が使えるか。nil はまだ試していない
    private(set) var apiAvailable: Bool?
    /// Apple Music API が使えない理由（設定画面・ホームに表示する）
    private(set) var apiProblem: String?
    /// ライブラリ（自分のプレイリスト・アルバム）を読めなかった理由
    private(set) var libraryProblem: String?

    @ObservationIgnored private var traitsCache: [String: [String]] = [:]
    /// テストで差し替える
    @ObservationIgnored private let api: AppleMusicAPI

    init(status: MusicAuthorization.Status = MusicAuthorization.currentStatus, api: AppleMusicAPI = .shared) {
        self.status = status
        self.api = api
    }

    func requestAuthorization() async {
        status = await MusicAuthorization.request()
    }

    /// カタログを引く国を、Apple Music のアカウントの国に合わせる
    func updateStorefront() async {
        guard isAuthorized, let code = try? await MusicDataRequest.currentCountryCode, code.count == 2 else { return }
        UserDefaults.standard.set(code.lowercased(), forKey: AppleMusicCatalog.storefrontKey)
    }

    /// Apple Music API が使えたことを記録する。前に使えなかったときの説明も消す
    private func noteAPISuccess() {
        apiAvailable = true
        apiProblem = nil
    }

    /// 開発者トークンやユーザートークンの取得に失敗したことを記録する
    private func noteAPIFailure(_ error: Error) {
        if case AppleMusicAPI.Failure.notAuthorized = error { status = MusicAuthorization.currentStatus }
        let text = String(describing: error)
        if text.contains("developerToken") || text.contains("DeveloperToken") {
            apiAvailable = false
            apiProblem = "検索・おすすめ・ライブラリ・音質情報に必要な Apple Music API を使えませんでした。有料の Apple Developer Program のアカウントで署名し、MusicKit を有効にしたアプリでのみ使えます。設定が済んでいるときは、インターネットの接続を確かめて、もう一度お試しください。"
        } else if text.contains("userToken") || text.contains("UserToken") || text.contains("privacyAcknowledgement")
                    || text.contains("userNotSignedIn") {
            noteAPISuccess()
            libraryProblem = "Apple Musicのアカウントにアクセスできません。このiPhoneでApple Musicにサインインし、ミュージックアプリで「ライブラリを同期」をオンにしてください（シミュレータではサインインできません）。"
        }
    }

    func search(_ term: String) async throws -> SearchHits {
        var request = MusicCatalogSearchRequest(term: term, types: [Song.self, Album.self, Playlist.self, Artist.self])
        // Apple Music の 1 回の上限
        request.limit = 25
        request.includeTopResults = true
        let response: MusicCatalogSearchResponse
        do {
            response = try await Self.retrying { try await request.response() }
            noteAPISuccess()
        } catch let error as MusicTokenRequestError {
            noteAPIFailure(error)
            throw AppleMusicAPI.Failure.token(error)
        }
        return SearchHits(songs: response.songs.map { SearchHit($0) },
                          artists: response.artists.map { SearchHit($0) },
                          albums: response.albums.map { SearchHit($0) },
                          playlists: response.playlists.map { SearchHit($0) },
                          top: response.topResults.compactMap { result in
                              switch result {
                              case .song(let song): SearchHit(song)
                              case .artist(let artist): SearchHit(artist)
                              case .album(let album): SearchHit(album)
                              case .playlist(let playlist): SearchHit(playlist)
                              default: nil
                              }
                          },
                          term: term)
    }

    /// MusicKit の型付きの問い合わせも、サーバーがときどき答えないことがあるので（`AppleMusicAPI`）、少し待って試し直す
    private static func retrying<Value>(_ ask: () async throws -> Value) async throws -> Value {
        for delay in [0.3, 0.8, 1.5] {
            do { return try await ask() } catch {
                // トークンが取れない・つながらないときは、試し直してもすぐには変わらない
                if error is MusicTokenRequestError || LoadFailure(error) == .offline || Task.isCancelled { throw error }
            }
            try await Task.sleep(for: .seconds(delay))
        }
        return try await ask()
    }

    /// 曲の対応音質（"lossless", "atmos" など）
    func audioTraits(ofSong id: String) async -> [String] {
        if let cached = traitsCache[id] { return cached }
        guard isAuthorized else { return [] }
        do {
            let data = try await api.data("catalog/\(AppleMusicCatalog.storefront)/songs/\(id)", ["extend": "audioVariants"])
            noteAPISuccess()
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let attributes = ((json?["data"] as? [[String: Any]])?.first)?["attributes"] as? [String: Any]
            let traits = Set(["audioTraits", "audioVariants"].flatMap { attributes?[$0] as? [String] ?? [] })
            traitsCache[id] = Array(traits)
            return Array(traits)
        } catch {
            noteAPIFailure(error)
            return []
        }
    }

    /// ホーム画面のおすすめの棚。Apple の再生履歴も読み、「最近再生した項目」（`RecentPlays`）に混ぜる
    func homeShelves() async -> [CatalogShelf] {
        guard isAuthorized, apiAvailable != false else { return [] }
        var shelves: [CatalogShelf] = []

        let recent: MusicRecentlyPlayedContainerResponse?
        do {
            recent = try await Self.retrying { try await MusicRecentlyPlayedContainerRequest().response() }
            noteAPISuccess()
        } catch {
            noteAPIFailure(error)
            recent = nil
        }
        if apiAvailable == false { return [] }
        if let recent {
            let items = recent.items.compactMap { item -> CatalogCollection? in
                switch item {
                case .album(let album): CatalogCollection(album)
                case .playlist(let playlist): CatalogCollection(playlist)
                default: nil
                }
            }.filter(Self.isPlayableOnSonos)
            RecentPlays.shared.merge(items, at: Date())
        }

        if let response = try? await Self.retrying({ try await MusicPersonalRecommendationsRequest().response() }) {
            let repeated = RecentPlays.shared.items.isEmpty ? [] : await recentlyPlayedRecommendations()
            for recommendation in response.recommendations
            where !repeated.contains(recommendation.id.rawValue) && !repeated.contains(recommendation.title ?? "") {
                let items = (recommendation.albums.map { CatalogCollection($0) }
                             + recommendation.playlists.map { CatalogCollection($0) }).filter(Self.isPlayableOnSonos)
                if !items.isEmpty {
                    shelves.append(CatalogShelf(service: .appleMusic, title: recommendation.title ?? "おすすめ", items: items))
                }
            }
        }
        return shelves
    }

    /// おすすめのうち、「最近の再生」の ID と題名。「最近再生した項目」と重なるので隠す。
    /// MusicKit ではおすすめの種類が分からないので、Apple Music API で調べる。調べられなければ空（何も隠さない）
    func recentlyPlayedRecommendations() async -> Set<String> {
        struct Recommendation: Decodable, Sendable {
            struct Attributes: Decodable, Sendable {
                struct Title: Decodable, Sendable { var stringForDisplay: String? }
                var kind: String?
                var title: Title?
            }
            var id: String
            var attributes: Attributes?
        }
        let found = try? await api.get(AppleMusicCatalog.Page<Recommendation>.self, "me/recommendations", ["l": AppleMusicCatalog.language])
        return Set((found?.data ?? []).filter { $0.attributes?.kind == "recently-played" }
            .flatMap { [$0.id, $0.attributes?.title?.stringForDisplay].compactMap { $0 } })
    }

    private static func isPlayableOnSonos(_ collection: CatalogCollection) -> Bool {
        collection.kind == .album ? AppleMusicSonos.isCatalogAlbumID(collection.serviceID) || collection.serviceID.hasPrefix("l.")
            : AppleMusicSonos.isCatalogPlaylistID(collection.serviceID)
    }

    // MARK: - Library（自分のプレイリスト・アルバム）

    // この 2 つは、前に API が使えなかったときも試し直す（「もう一度確認」や、引っ張って更新したときに呼ばれるため）

    enum LibraryKind: Sendable { case playlists, albums, artists, songs }

    /// 読み込んだライブラリ。開き直したときに、読み込みを待たずに出す
    struct Library {
        var playlists: [LibraryEntry<CatalogCollection>] = []
        var albums: [LibraryEntry<CatalogCollection>] = []
        /// カタログにないアーティストは、`serviceID` が空になる
        var artists: [LibraryEntry<CatalogArtist>] = []
        /// カタログにない曲（自分で取り込んだ曲）は、`serviceID` がライブラリの ID（i.）になる
        var songs: [LibraryEntry<CatalogTrack>] = []

        /// 最近追加したアルバムとプレイリスト（新しい順）
        func recent(limit: Int) -> [LibraryEntry<CatalogCollection>] {
            Array((albums + playlists).filter { $0.dateAdded != nil }
                .sorted { ($0.dateAdded ?? "") > ($1.dateAdded ?? "") }.prefix(limit))
        }
    }

    private(set) var library = Library()

    /// ライブラリの一覧をすべて読み、`library` に入れる。失敗したときは、前に読んだ分を残す
    func loadLibrary(_ kind: LibraryKind) async {
        guard isAuthorized else { return }
        let (items, complete) = await libraryItems(Self.libraryPath(kind), query: Self.libraryQuery(kind), all: true)
        guard !Task.isCancelled else { return }
        switch kind {
        case .playlists: if complete || library.playlists.isEmpty { library.playlists = items.compactMap(Self.playlist) }
        case .albums: if complete || library.albums.isEmpty { library.albums = items.compactMap(Self.album) }
        case .artists: if complete || library.artists.isEmpty { library.artists = items.compactMap(Self.artist) }
        case .songs: if complete || library.songs.isEmpty { library.songs = items.compactMap(Self.song) }
        }
    }

    /// 「最近追加した項目」に使うアルバムとプレイリストを読む
    func loadRecentlyAdded() async {
        guard isAuthorized, apiAvailable != false else { return }
        await loadLibrary(.albums)
        await loadLibrary(.playlists)
    }

    private static func libraryPath(_ kind: LibraryKind) -> String {
        switch kind {
        case .playlists: "me/library/playlists"
        case .albums: "me/library/albums"
        case .artists: "me/library/artists"
        case .songs: "me/library/songs"
        }
    }

    private static func libraryQuery(_ kind: LibraryKind) -> [String: String] {
        kind == .albums || kind == .artists ? ["include": "catalog"] : [:]
    }

    /// ライブラリのプレイリスト（ID が p. で始まり、Sonos で再生できる）の、最初の 100 件
    func libraryPlaylists() async -> [CatalogCollection] {
        guard isAuthorized else { return [] }
        return await libraryItems(Self.libraryPath(.playlists), all: false).items.compactMap(Self.playlist).map(\.value)
    }

    /// ライブラリのアルバムの、最初の 100 件
    func libraryAlbums() async -> [CatalogCollection] {
        guard isAuthorized else { return [] }
        return await libraryItems(Self.libraryPath(.albums), query: Self.libraryQuery(.albums), all: false).items
            .compactMap(Self.album).map(\.value)
    }

    /// ライブラリにある、そのアーティストのアルバム
    func albums(ofLibraryArtist id: String) async throws -> [LibraryEntry<CatalogCollection>] {
        guard isAuthorized else { throw AppleMusicAPI.Failure.notAuthorized }
        var items: [[String: Any]] = []
        while let page = try await page("\(Self.libraryPath(.artists))/\(id)/albums", query: Self.libraryQuery(.albums), offset: items.count) {
            items += page.items
            if !page.hasMore { break }
        }
        return items.compactMap(Self.album)
    }

    private static func playlist(_ item: [String: Any]) -> LibraryEntry<CatalogCollection>? {
        guard let id = item["id"] as? String, let attributes = item["attributes"] as? [String: Any],
              let name = attributes["name"] as? String else { return nil }
        return LibraryEntry(id: id, value: CatalogCollection(service: .appleMusic, kind: .playlist, serviceID: id, title: name,
                                                             subtitle: "ライブラリ", artworkURL: artworkURL(attributes["artwork"]),
                                                             artworkColor: artworkColor(attributes["artwork"])),
                            dateAdded: attributes["dateAdded"] as? String)
    }

    /// ライブラリの ID（l. で始まり、Sonos で再生できる）で出す。カタログの ID で開くと、追加していない曲まで出るため。
    /// カタログの ID は、アーティストのページやお気に入りなどに使う。カタログにないもの（自分で取り込んだ CD など）では nil
    private static func album(_ item: [String: Any]) -> LibraryEntry<CatalogCollection>? {
        guard let id = item["id"] as? String, let attributes = item["attributes"] as? [String: Any],
              let name = attributes["name"] as? String else { return nil }
        let catalog = catalogItem(of: item)
        return LibraryEntry(id: id, value: CatalogCollection(service: .appleMusic, kind: .album,
                                                             serviceID: id, title: name,
                                                             subtitle: attributes["artistName"] as? String ?? "",
                                                             artworkURL: artworkURL(attributes["artwork"]),
                                                             releaseDate: attributes["releaseDate"] as? String,
                                                             catalogID: catalog?["id"] as? String,
                                                             artworkColor: artworkColor(attributes["artwork"])
                                                                ?? artworkColor((catalog?["attributes"] as? [String: Any])?["artwork"])),
                            dateAdded: attributes["dateAdded"] as? String)
    }

    /// ライブラリのアーティストには写真がないので、カタログのものを使う
    private static func artist(_ item: [String: Any]) -> LibraryEntry<CatalogArtist>? {
        guard let id = item["id"] as? String, let attributes = item["attributes"] as? [String: Any],
              let name = attributes["name"] as? String else { return nil }
        let catalog = catalogItem(of: item)
        let artwork = (catalog?["attributes"] as? [String: Any])?["artwork"]
        return LibraryEntry(id: id, value: CatalogArtist(service: .appleMusic, serviceID: catalog?["id"] as? String ?? "", name: name,
                                                         artworkURL: artworkURL(artwork), artworkColor: artworkColor(artwork)))
    }

    private static func song(_ item: [String: Any]) -> LibraryEntry<CatalogTrack>? {
        guard let id = item["id"] as? String, var track = track(item) else { return nil }
        if track.serviceID.isEmpty { track.serviceID = id }
        return LibraryEntry(id: id, value: track)
    }

    private static func catalogItem(of item: [String: Any]) -> [String: Any]? {
        (((item["relationships"] as? [String: Any])?["catalog"] as? [String: Any])?["data"] as? [[String: Any]])?.first
    }

    /// 端末のミュージックライブラリにあるプレイリスト（開発者トークンがなくても読める）。
    /// Sonos のお気に入りのプレイリスト（ID が p. で始まる）を開くときに使う。
    /// ID で見つからなければ名前で探す（端末のライブラリでの ID が Apple Music の ID と違うことがあるため）
    private func deviceLibraryPlaylist(id: String, name: String) async throws -> Playlist? {
        guard isAuthorized else { return nil }
        var byID = MusicLibraryRequest<Playlist>()
        byID.filter(matching: \.id, equalTo: MusicItemID(id))
        var playlist = try? await byID.response().items.first
        if playlist == nil {
            var byName = MusicLibraryRequest<Playlist>()
            byName.filter(matching: \.name, equalTo: name)
            playlist = try await byName.response().items.first
        }
        return playlist
    }

    /// 端末のミュージックライブラリにあるプレイリストの表紙（自分で設定した画像も含む）。`musickit://` の URL のことがある
    func deviceLibraryPlaylistArtwork(id: String, name: String) async -> URL? {
        (try? await deviceLibraryPlaylist(id: id, name: name))?.artwork?.url(width: 600, height: 600)
    }

    func deviceLibraryPlaylistTracks(id: String, name: String) async throws -> [CatalogTrack] {
        guard let playlist = try await deviceLibraryPlaylist(id: id, name: name) else { return [] }
        let detailed = try await playlist.with([.tracks])
        return (detailed.tracks ?? []).map { track in
            // 端末のライブラリの画像は musickit:// の URL で、読めないこともある（`TrackArtwork` で確かめて使う）
            CatalogTrack(service: .appleMusic, serviceID: "", title: track.title, artist: track.artistName,
                         album: track.albumTitle, albumID: nil,
                         artworkURL: track.artwork?.url(width: 600, height: 600),
                         duration: track.duration, number: nil)
        }
    }

    /// 端末のミュージックライブラリにあるアルバムの曲（ID が l. で始まるライブラリのアルバム）。
    /// ID で見つからなければアルバム名で探す
    func deviceLibraryAlbumTracks(id: String, name: String) async throws -> [CatalogTrack] {
        guard isAuthorized else { return [] }
        var byID = MusicLibraryRequest<Album>()
        byID.filter(matching: \.id, equalTo: MusicItemID(id))
        var album = try? await byID.response().items.first
        if album == nil {
            var byName = MusicLibraryRequest<Album>()
            byName.filter(matching: \.title, equalTo: name)
            album = try await byName.response().items.first
        }
        guard let album else { return [] }
        let detailed = try await album.with([.tracks])
        return (detailed.tracks ?? []).enumerated().map { index, track in
            CatalogTrack(service: .appleMusic, serviceID: "", title: track.title, artist: track.artistName,
                         album: track.albumTitle, albumID: nil, artworkURL: nil,
                         duration: track.duration, number: track.trackNumber ?? index + 1)
        }
    }

    private static func libraryPath(_ collection: CatalogCollection) -> String {
        "me/library/\(collection.kind == .album ? "albums" : "playlists")/\(collection.serviceID)"
    }

    /// ライブラリのアルバム・プレイリストの名前と画像。自分で設定した表紙も返る
    func libraryDetails(of collection: CatalogCollection) async -> CatalogCollection? {
        guard isAuthorized, let data = try? await api.data(Self.libraryPath(collection)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let attributes = (json["data"] as? [[String: Any]])?.first?["attributes"] as? [String: Any],
              let name = attributes["name"] as? String else { return nil }
        var found = collection
        found.title = name
        found.subtitle = attributes["artistName"] as? String ?? "ライブラリ"
        found.artworkURL = Self.artworkURL(attributes["artwork"], side: 600) ?? collection.artworkURL
        found.artworkColor = Self.artworkColor(attributes["artwork"]) ?? collection.artworkColor
        return found
    }

    /// ライブラリのアルバム・プレイリストの曲。カタログにない曲は ID が空になる
    func libraryTracks(of collection: CatalogCollection) async throws -> [CatalogTrack] {
        guard isAuthorized else { throw AppleMusicAPI.Failure.notAuthorized }
        var items: [[String: Any]] = []
        while let page = try await page("\(Self.libraryPath(collection))/tracks", offset: items.count) {
            items += page.items
            if !page.hasMore { break }
        }
        return items.compactMap(Self.track)
    }

    private static func track(_ item: [String: Any]) -> CatalogTrack? {
        guard let attributes = item["attributes"] as? [String: Any],
              let name = attributes["name"] as? String else { return nil }
        let catalogID = (attributes["playParams"] as? [String: Any])?["catalogId"] as? String
        return CatalogTrack(service: .appleMusic, serviceID: catalogID ?? "", title: name,
                            artist: attributes["artistName"] as? String ?? "",
                            album: attributes["albumName"] as? String, albumID: nil,
                            artworkURL: artworkURL(attributes["artwork"]),
                            duration: (attributes["durationInMillis"] as? Double).map { $0 / 1000 },
                            number: attributes["trackNumber"] as? Int,
                            explicit: attributes["contentRating"] as? String == "explicit",
                            releaseDate: attributes["releaseDate"] as? String)
    }

    /// ライブラリの項目。途中のページで失敗したら、そこまでの分を返す（`complete` は false）
    private func libraryItems(_ path: String, query: [String: String] = [:], all: Bool) async -> (items: [[String: Any]], complete: Bool) {
        var items: [[String: Any]] = []
        do {
            while let page = try await page(path, query: query, offset: items.count) {
                noteAPISuccess()
                libraryProblem = nil
                items += page.items
                if !all || !page.hasMore { break }
                // 残りの件数が分かれば、何ページかを同時に読む
                if let total = page.total, total > items.count {
                    for data in try await pages(path, query: query, offsets: Array(stride(from: items.count, to: total, by: Self.pageSize))) {
                        switch data {
                        case .success(let data): items += try Self.parse(data).items
                        case .failure(let error): throw error
                        }
                    }
                    break
                }
            }
        } catch {
            // 画面を離れて止めただけなら、失敗として見せない
            if Task.isCancelled { return (items, false) }
            libraryProblem = nil
            noteAPIFailure(error)
            if libraryProblem == nil, apiAvailable != false {
                libraryProblem = "Apple Musicのライブラリを読み込めませんでした（\(error.localizedDescription)）"
            }
            return (items, false)
        }
        return (items, true)
    }

    private static let pageSize = 100

    /// 続きのページを 4 つずつ同時に読み、順番どおりに返す。失敗したら、そこで止める
    private func pages(_ path: String, query: [String: String], offsets: [Int]) async throws -> [Result<Data, Error>] {
        let api = api
        var results: [Result<Data, Error>] = []
        for start in stride(from: 0, to: offsets.count, by: 4) {
            try Task.checkCancellation()
            let batch = offsets[start..<min(start + 4, offsets.count)]
            let found = await withTaskGroup(of: (Int, Result<Data, Error>).self) { group in
                for offset in batch {
                    group.addTask {
                        do { return (offset, .success(try await api.data(path, Self.pageQuery(query, offset: offset)))) } catch {
                            return (offset, .failure(error))
                        }
                    }
                }
                return await group.reduce(into: [Int: Result<Data, Error>]()) { $0[$1.0] = $1.1 }
            }
            results += batch.compactMap { found[$0] }
            if found.values.contains(where: { if case .failure = $0 { true } else { false } }) { break }
        }
        return results
    }

    private nonisolated static func pageQuery(_ query: [String: String], offset: Int) -> [String: String] {
        query.merging(["limit": "100", "offset": "\(offset)"]) { a, _ in a }
    }

    private static func parse(_ data: Data) throws -> (items: [[String: Any]], hasMore: Bool, total: Int?) {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["data"] as? [[String: Any]] ?? [], json?["next"] != nil, (json?["meta"] as? [String: Any])?["total"] as? Int)
    }

    /// Apple Music API の一覧の、`offset` 件目からの 1 ページ（1 回の上限は 100 件）。項目がなければ nil
    private func page(_ path: String, query: [String: String] = [:], offset: Int) async throws
        -> (items: [[String: Any]], hasMore: Bool, total: Int?)? {
        let page = try Self.parse(await api.data(path, Self.pageQuery(query, offset: offset)))
        return page.items.isEmpty && offset > 0 ? nil : page
    }

    /// Apple Music API の artwork の背景色（`1a2b3c`）
    private static func artworkColor(_ value: Any?) -> String? { (value as? [String: Any])?["bgColor"] as? String }

    /// Apple Music API の artwork（url に {w}x{h} が入っている）
    private static func artworkURL(_ value: Any?, side: Int = 400) -> URL? {
        guard let artwork = value as? [String: Any], let template = artwork["url"] as? String else { return nil }
        return URL(string: template.replacingOccurrences(of: "{w}", with: "\(side)").replacingOccurrences(of: "{h}", with: "\(side)"))
    }
}

private extension SearchHit {
    init(_ song: Song) { self.init(item: .song(CatalogTrack(song))) }
    init(_ artist: Artist) { self.init(item: .artist(CatalogArtist(artist), .catalogArtist(CatalogArtist(artist)))) }
    init(_ album: Album) { self.init(item: .album(CatalogCollection(album), .collection(CatalogCollection(album)))) }
    init(_ playlist: Playlist) {
        self.init(item: .playlist(CatalogCollection(playlist), .collection(CatalogCollection(playlist))))
    }
}
