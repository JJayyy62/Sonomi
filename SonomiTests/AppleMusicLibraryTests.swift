import Foundation
import Synchronization
import Testing
@testable import Sonomi

/// Apple Music への追加とお気に入り
@MainActor
struct AppleMusicLibraryTests {
    private final class Server: Sendable {
        private let state = Mutex<(requests: [URLRequest], status: Int, body: String)>(([], 200, "{}"))
        var requests: [URLRequest] { state.withLock { $0.requests } }
        func answer(_ status: Int, _ body: String = "") { state.withLock { $0.status = status; $0.body = body } }
        func receive(_ request: URLRequest) -> (Data, Int) {
            state.withLock { $0.requests.append(request); return (Data($0.body.utf8), $0.status) }
        }
    }

    private let server = Server()

    private func library(retries: Int = 0) -> AppleMusicLibrary {
        let server = server
        return AppleMusicLibrary(api: AppleMusicAPI(retryDelays: Array(repeating: .zero, count: retries)) { server.receive($0) },
                                 gathering: .zero)
    }

    private func song(_ id: String) -> ServiceContent { .song(.appleMusic, id: id, title: "曲") }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func json(_ request: URLRequest) throws -> NSDictionary {
        let body = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }

    // MARK: 対象

    @Test func onlyAppleMusicCatalogItemsCanBeAdded() {
        #expect(CatalogItem(song("12")) != nil)
        #expect(CatalogItem(.album(.appleMusic, id: "34", title: "")) != nil)
        #expect(CatalogItem(.playlist(.appleMusic, id: "pl.a", title: "")) != nil)
        // 自分のライブラリにだけあるもの、ID の分からない曲、Spotify
        #expect(CatalogItem(song("")) == nil)
        #expect(CatalogItem(song("i.a")) == nil)
        #expect(CatalogItem(.album(.appleMusic, id: "l.a", title: "")) == nil)
        #expect(CatalogItem(.playlist(.appleMusic, id: "p.a", title: "")) == nil)
        #expect(CatalogItem(.song(.spotify, id: "12", title: "")) == nil)
    }

    // MARK: 書き込み

    @Test func addingToTheLibrary() async throws {
        server.answer(202)
        let library = library()
        let album = try #require(CatalogItem(.album(.appleMusic, id: "34", title: "")))
        try await library.addToLibrary(album)
        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/v1/me/library")
        #expect(query(request) == ["ids[albums]": "34"])
        #expect(library.state(of: album).inLibrary == true)
        #expect(library.state(of: album).isFavorite == nil)
    }

    @Test func favoriting() async throws {
        server.answer(202)
        let library = library()
        let item = try #require(CatalogItem(song("12")))
        try await library.favorite(item)
        let request = try #require(server.requests.first)
        #expect(request.url?.path() == "/v1/me/favorites")
        #expect(query(request) == ["ids[songs]": "12"])
        #expect(library.state(of: item).isFavorite == true)
    }

    /// 断られたのに、追加済みと見せない
    @Test func aRejectedFavoriteIsNotShownAsDone() async throws {
        server.answer(403)
        let library = library()
        let item = try #require(CatalogItem(song("12")))
        await #expect(throws: AppleMusicAPI.Failure.self) { try await library.favorite(item) }
        #expect(library.state(of: item).isFavorite != true)
    }

    @Test func addingSongsToAPlaylistKeepsTheOrder() async throws {
        server.answer(204)
        try await library().add(songIDs: ["3", "1", "2"], toPlaylist: "p.x")
        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/v1/me/library/playlists/p.x/tracks")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(try json(request) == ["data": [["id": "3", "type": "songs"], ["id": "1", "type": "songs"], ["id": "2", "type": "songs"]]])
    }

    @Test func creatingAPlaylistWithSongs() async throws {
        server.answer(201, #"{"data":[{"id":"p.new"}]}"#)
        try await library().createPlaylist(named: "夜", songIDs: ["7"])
        let request = try #require(server.requests.first)
        #expect(request.url?.path() == "/v1/me/library/playlists")
        #expect(try json(request) == ["attributes": ["name": "夜"],
                                      "relationships": ["tracks": ["data": [["id": "7", "type": "songs"]]]]])
    }

    /// 受け付けられたか分からない失敗で試し直すと、同じ曲が 2 回入ることがある
    @Test func anUncertainWriteIsNotRepeated() async {
        server.answer(500)
        let library = library(retries: 2)
        await #expect(throws: AppleMusicAPI.Failure.self) { try await library.add(songIDs: ["1"], toPlaylist: "p.x") }
        #expect(server.requests.count == 1)
    }

    /// 受け付けられていないと分かる失敗は試し直す
    @Test func aRefusedWriteIsRepeated() async {
        server.answer(429)
        let library = library(retries: 2)
        await #expect(throws: AppleMusicAPI.Failure.self) { try await library.add(songIDs: ["1"], toPlaylist: "p.x") }
        #expect(server.requests.count == 3)
    }

    // MARK: 状態

    @Test func statesAreAskedTogetherAndRemembered() async throws {
        server.answer(200, #"""
        {"data":[
          {"id":"1","attributes":{"inFavorites":true},"relationships":{"library":{"data":[{"id":"i.a"}]}}},
          {"id":"2","attributes":{"inFavorites":false},"relationships":{"library":{"data":[]}}},
          {"id":"3","attributes":{}}
        ]}
        """#)
        let library = library()
        let items = ["1", "2", "3"].compactMap { CatalogItem(song($0)) }
        async let a: Void = library.refresh(items[0])
        async let b: Void = library.refresh(items[1])
        async let c: Void = library.refresh(items[2])
        _ = await (a, b, c)
        #expect(server.requests.count == 1)
        let request = try #require(server.requests.first)
        let asked = query(request)
        #expect(Set(asked["ids"]?.split(separator: ",").map(String.init) ?? []) == ["1", "2", "3"])
        #expect(asked["include"] == "library")
        #expect(asked["extend"] == "inFavorites")
        #expect(library.state(of: items[0]) == .init(inLibrary: true, isFavorite: true))
        #expect(library.state(of: items[1]) == .init(inLibrary: false, isFavorite: false))
        #expect(library.state(of: items[2]) == .init(inLibrary: nil, isFavorite: nil))

        await library.refresh(items[0])
        #expect(server.requests.count == 1)
    }

    /// Apple 側に反映されるまで時間がかかるので、追加した直後に「まだ」と言われても戻さない
    @Test func aStaleAnswerDoesNotUndoAnAddition() async throws {
        server.answer(202)
        let library = library()
        let item = try #require(CatalogItem(song("1")))
        try await library.favorite(item)
        server.answer(200, #"{"data":[{"id":"1","attributes":{"inFavorites":false},"relationships":{"library":{"data":[]}}}]}"#)
        await library.refresh(item)
        #expect(library.state(of: item).isFavorite == true)
        #expect(library.state(of: item).inLibrary == false)
    }

    /// 曲を足せないプレイリスト（購読しているだけのもの）は選ばせない
    @Test func onlyEditablePlaylistsAreOffered() async throws {
        server.answer(200, #"""
        {"data":[
          {"id":"p.1","attributes":{"name":"自分の","canEdit":true}},
          {"id":"p.2","attributes":{"name":"購読中","canEdit":false}}
        ]}
        """#)
        #expect(try await library().editablePlaylists().map(\.title) == ["自分の"])
    }

    @Test func aFailureToListPlaylistsIsReported() async {
        server.answer(500)
        let library = library()
        await #expect(throws: AppleMusicAPI.Failure.self) { try await library.editablePlaylists() }
    }
}

/// メニューから共有するリンク
struct SharePageTests {
    @Test func appleMusicPages() {
        let adapter = AppleMusicAdapter()
        #expect(adapter.sharePage(of: .song(.appleMusic, id: "12", title: ""), region: "JP")?.absoluteString
                == "https://music.apple.com/jp/song/12")
        #expect(adapter.sharePage(of: .album(.appleMusic, id: "34", title: ""), region: "jp")?.absoluteString
                == "https://music.apple.com/jp/album/34")
        #expect(adapter.sharePage(of: .playlist(.appleMusic, id: "pl.a", title: ""), region: "jp")?.absoluteString
                == "https://music.apple.com/jp/playlist/pl.a")
        // 自分のライブラリのものは、ほかの人が開けるページがない
        #expect(adapter.sharePage(of: .playlist(.appleMusic, id: "p.a", title: ""), region: "jp") == nil)
        #expect(adapter.sharePage(of: .song(.appleMusic, id: "", title: ""), region: "jp") == nil)
    }

    @Test func spotifyPages() {
        #expect(SpotifyAdapter().sharePage(of: .song(.spotify, id: "abc", title: ""), region: "jp")?.absoluteString
                == "https://open.spotify.com/track/abc")
    }
}

/// メニューの「アーティストへ移動」と、追加の結果の知らせ
struct CatalogMenuTests {
    private func track(_ service: StreamingService, _ id: String) -> CatalogTrack {
        CatalogTrack(service: service, serviceID: id, title: "曲", artist: "人")
    }

    @Test func theArtistOpensOnlyForKnownSongs() {
        #expect(AppRoute.artist(ofTrack: track(.appleMusic, "12"), isConnected: true)
                == .artist(of: CatalogSong(service: .appleMusic, id: "12")))
        #expect(AppRoute.artist(ofTrack: track(.appleMusic, ""), isConnected: true) == nil)
        #expect(AppRoute.artist(ofTrack: track(.spotify, "a"), isConnected: false) == nil)
    }

    @Test func playlistAdditionsAreAppleMusicOnly() {
        #expect(PlaylistAddition.canAdd(track(.appleMusic, "12").content))
        #expect(PlaylistAddition.canAdd(.playlist(.appleMusic, id: "p.a", title: "")))
        #expect(!PlaylistAddition.canAdd(track(.appleMusic, "").content))
        #expect(!PlaylistAddition.canAdd(track(.spotify, "a").content))
    }

    @Test func songsLeftOutAreReported() {
        #expect(PlaylistAddition.doneMessage(playlist: "夜", skipped: 0) == "「夜」に追加しました")
        #expect(PlaylistAddition.doneMessage(playlist: "夜", skipped: 2).contains("2曲を除く"))
    }

    @MainActor @Test func failuresAreExplained() {
        #expect(LibraryActions.message(for: AppleMusicAPI.Failure.status(403)).contains("ライブラリを同期"))
        #expect(LibraryActions.message(for: URLError(.notConnectedToInternet)).contains("インターネット"))
        #expect(!LibraryActions.message(for: AppleMusicAPI.Failure.status(500)).contains("ライブラリを同期"))
    }
}
