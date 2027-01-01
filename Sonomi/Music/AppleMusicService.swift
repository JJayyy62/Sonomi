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

    /// ホーム画面の棚（最近再生した項目＋おすすめ）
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
            if !items.isEmpty { shelves.append(CatalogShelf(service: .appleMusic, title: "最近再生した項目", items: items)) }
        }

        if let response = try? await Self.retrying({ try await MusicPersonalRecommendationsRequest().response() }) {
            for recommendation in response.recommendations {
                let items = (recommendation.albums.map { CatalogCollection($0) }
                             + recommendation.playlists.map { CatalogCollection($0) }).filter(Self.isPlayableOnSonos)
                if !items.isEmpty {
                    shelves.append(CatalogShelf(service: .appleMusic, title: recommendation.title ?? "おすすめ", items: items))
                }
            }
        }
        return shelves
    }

    private static func isPlayableOnSonos(_ collection: CatalogCollection) -> Bool {
        collection.kind == .album ? AppleMusicSonos.isCatalogAlbumID(collection.serviceID) || collection.serviceID.hasPrefix("l.")
            : AppleMusicSonos.isCatalogPlaylistID(collection.serviceID)
    }

    // MARK: - Library（自分のプレイリスト・アルバム）

    // この 2 つは、前に API が使えなかったときも試し直す（「もう一度確認」や、引っ張って更新したときに呼ばれるため）

    /// ライブラリのプレイリスト（ID が p. で始まり、Sonos で再生できる）。`all` でなければ、最初の 100 件だけ
    func libraryPlaylists(all: Bool = false) async -> [CatalogCollection] {
        guard isAuthorized else { return [] }
        return await libraryItems("me/library/playlists", all: all).compactMap { item in
            guard let id = item["id"] as? String, let attributes = item["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { return nil }
            return CatalogCollection(service: .appleMusic, kind: .playlist, serviceID: id, title: name,
                                     subtitle: "ライブラリ", artworkURL: Self.artworkURL(attributes["artwork"]))
        }
    }

    /// ライブラリのアルバム。カタログにもあるアルバムは、アーティストのページなども開けるようカタログの ID にし、
    /// カタログにないもの（自分で取り込んだ CD など）はライブラリの ID（l. で始まり、Sonos で再生できる）のまま出す。
    /// `all` でなければ、最初の 100 件だけ
    func libraryAlbums(all: Bool = false) async -> [CatalogCollection] {
        guard isAuthorized else { return [] }
        return await libraryItems("me/library/albums", query: ["include": "catalog"], all: all).compactMap { item in
            guard let libraryID = item["id"] as? String, let attributes = item["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { return nil }
            let catalog = ((item["relationships"] as? [String: Any])?["catalog"] as? [String: Any])?["data"] as? [[String: Any]]
            return CatalogCollection(service: .appleMusic, kind: .album, serviceID: catalog?.first?["id"] as? String ?? libraryID, title: name,
                                     subtitle: attributes["artistName"] as? String ?? "",
                                     artworkURL: Self.artworkURL(attributes["artwork"]))
        }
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
        return items.compactMap { item in
            guard let attributes = item["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { return nil }
            let catalogID = (attributes["playParams"] as? [String: Any])?["catalogId"] as? String
            return CatalogTrack(service: .appleMusic, serviceID: catalogID ?? "", title: name,
                                artist: attributes["artistName"] as? String ?? "",
                                album: attributes["albumName"] as? String, albumID: nil,
                                artworkURL: Self.artworkURL(attributes["artwork"]),
                                duration: (attributes["durationInMillis"] as? Double).map { $0 / 1000 },
                                number: attributes["trackNumber"] as? Int,
                                explicit: attributes["contentRating"] as? String == "explicit",
                                releaseDate: attributes["releaseDate"] as? String)
        }
    }

    /// ライブラリの項目。途中のページで失敗したら、そこまでの分を返す
    private func libraryItems(_ path: String, query: [String: String] = [:], all: Bool) async -> [[String: Any]] {
        var items: [[String: Any]] = []
        do {
            while let page = try await page(path, query: query, offset: items.count) {
                noteAPISuccess()
                libraryProblem = nil
                items += page.items
                if !all || !page.hasMore { break }
            }
        } catch {
            // 画面を離れて止めただけなら、失敗として見せない
            if Task.isCancelled { return items }
            libraryProblem = nil
            noteAPIFailure(error)
            if libraryProblem == nil, apiAvailable != false {
                libraryProblem = "Apple Musicのライブラリを読み込めませんでした（\(error.localizedDescription)）"
            }
        }
        return items
    }

    /// Apple Music API の一覧の、`offset` 件目からの 1 ページ（1 回の上限は 100 件）。項目がなければ nil
    private func page(_ path: String, query: [String: String] = [:], offset: Int) async throws -> (items: [[String: Any]], hasMore: Bool)? {
        let data = try await api.data(path, query.merging(["limit": "100", "offset": "\(offset)"]) { a, _ in a })
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let items = json?["data"] as? [[String: Any]], !items.isEmpty else {
            return offset == 0 ? ([], false) : nil
        }
        return (items, json?["next"] != nil)
    }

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
