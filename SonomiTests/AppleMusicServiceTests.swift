import Foundation
import Synchronization
import Testing
@testable import Sonomi

/// Apple Music API のライブラリの読み込み
@MainActor
struct AppleMusicServiceTests {
    /// MusicKit のエラーと同じ名前の、テスト用のエラー
    enum TokenError: Error { case developerTokenRequestFailed, userNotSignedIn }

    final class Server: Sendable {
        private let state = Mutex<(failure: (any Error)?, total: Int, requests: [URL])>((nil, 0, []))
        var failure: (any Error)? {
            get { state.withLock { $0.failure } }
            set { state.withLock { $0.failure = newValue } }
        }
        var total: Int {
            get { state.withLock { $0.total } }
            set { state.withLock { $0.total = newValue } }
        }
        var requests: [URL] { state.withLock { $0.requests } }

        func answer(_ url: URL) throws -> Data {
            state.withLock { $0.requests.append(url) }
            if let failure { throw failure }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let offset = query.first { $0.name == "offset" }.flatMap { Int($0.value ?? "") } ?? 0
            let end = min(offset + 100, total)
            var json: [String: Any] = ["data": (offset..<max(end, offset)).map { index in
                ["id": "p.\(index)", "attributes": ["name": "項目\(index)"],
                 "relationships": ["catalog": ["data": [["id": "\(index)"]]]]] as [String: Any]
            }]
            if end < total { json["next"] = "/v1/next?offset=\(end)" }
            return try JSONSerialization.data(withJSONObject: json)
        }
    }

    private func service(_ server: Server) -> AppleMusicService {
        AppleMusicService(status: .authorized, api: AppleMusicAPI(retryDelays: []) { (try server.answer($0.url!), 200) })
    }

    /// MusicKit を有効にしたあと、アプリを開き直さなくても使えるようになる
    @Test func tryingAgainRecoversAfterTheTokenFailed() async {
        let server = Server()
        server.total = 1
        server.failure = TokenError.developerTokenRequestFailed
        let music = service(server)
        #expect(await music.libraryPlaylists().isEmpty)
        #expect(music.apiAvailable == false)
        #expect(music.apiProblem != nil)

        server.failure = nil
        #expect(await music.libraryPlaylists().count == 1)
        #expect(music.apiAvailable == true)
        #expect(music.apiProblem == nil)
    }

    @Test func notSignedInIsExplained() async {
        let server = Server()
        server.failure = TokenError.userNotSignedIn
        let music = service(server)
        _ = await music.libraryPlaylists()
        #expect(music.apiAvailable == true)
        #expect(music.libraryProblem?.contains("サインイン") == true)
    }

    /// 前の失敗の説明が、別の理由の失敗のあとに残らない
    @Test func theLatestProblemIsShown() async {
        let server = Server()
        let music = service(server)
        server.failure = TokenError.userNotSignedIn
        _ = await music.libraryPlaylists()
        server.failure = URLError(.badServerResponse)
        _ = await music.libraryPlaylists()
        #expect(music.libraryProblem?.contains("サインイン") == false)
    }

    @Test func longPlaylistsAreReadToTheEnd() async throws {
        let server = Server()
        server.total = 250
        let tracks = try await service(server).libraryTracks(of: CatalogCollection(
            service: .appleMusic, kind: .playlist, serviceID: "p.abc", title: "", subtitle: ""))
        #expect(tracks.map(\.title) == (0..<250).map { "項目\($0)" })
        #expect(server.requests.count == 3)
    }

    @Test func listsReadEverythingButShelvesReadOnePage() async {
        let server = Server()
        server.total = 200
        let music = service(server)
        await music.loadLibrary(.albums)
        #expect(music.library.albums.count == 200)
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.query()?.contains("include=catalog") == true })
        #expect(await music.libraryPlaylists().count == 100)
        #expect(server.requests.count == 3)
    }

    /// カタログにないアルバム（自分で取り込んだ CD など）も、ライブラリの ID で一覧に出す
    @Test func albumsOutsideTheCatalogAreListed() async {
        let json = #"""
        {"data": [
          {"id": "l.a", "attributes": {"name": "配信中", "artistName": "人"}, "relationships": {"catalog": {"data": [{"id": "12"}]}}},
          {"id": "l.b", "attributes": {"name": "取り込んだCD", "artistName": "人"}, "relationships": {"catalog": {"data": []}}},
          {"id": "l.c", "attributes": {"name": "関連なし"}}
        ]}
        """#
        let music = AppleMusicService(status: .authorized, api: AppleMusicAPI(retryDelays: []) { _ in (Data(json.utf8), 200) })
        let albums = await music.libraryAlbums()
        #expect(albums.map(\.serviceID) == ["l.a", "l.b", "l.c"])
        #expect(albums.map(\.catalogID) == ["12", nil, nil])
        #expect(albums.map(\.title) == ["配信中", "取り込んだCD", "関連なし"])
    }

    @Test func anEmptyLibraryIsNotAProblem() async {
        let music = service(Server())
        await music.loadLibrary(.playlists)
        #expect(music.library.playlists.isEmpty)
        #expect(music.apiAvailable == true)
        #expect(music.libraryProblem == nil)
    }
}
