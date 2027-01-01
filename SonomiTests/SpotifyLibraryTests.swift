import Foundation
import Synchronization
import Testing
@testable import Sonomi

/// Spotify のライブラリ（プレイリストと、保存したアルバム）の読み込み
@MainActor
struct SpotifyLibraryTests {
    private func service(_ answer: @escaping @Sendable (URL) throws -> (json: String, status: Int)) -> SpotifyService {
        SpotifyService(accessToken: "test") { request in
            let (json, status) = try answer(request.url!)
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private nonisolated static func playlists(_ url: URL, total: Int) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let offset = query.first { $0.name == "offset" }.flatMap { Int($0.value ?? "") } ?? 0
        let end = min(offset + 50, total)
        // 読めない項目（null）が混ざることがある
        let items = (offset..<end).map { $0 == 3 ? "null" : #"{"id": "\#($0)", "name": "一覧\#($0)"}"# }.joined(separator: ",")
        return #"{"items": [\#(items)], "next": \#(end < total ? #""https://api.spotify.com/next""# : "null")}"#
    }

    @Test func playlistsAreReadToTheEnd() async {
        let requests = Mutex(0)
        let spotify = service { url in
            #expect(url.path() == "/v1/me/playlists")
            requests.withLock { $0 += 1 }
            return (Self.playlists(url, total: 120), 200)
        }
        await spotify.loadLibrary(.playlists)
        #expect(spotify.playlists.map(\.id) == (0..<120).filter { $0 != 3 }.map(String.init))
        #expect(requests.withLock { $0 } == 3)
        #expect(spotify.libraryProblem == nil)
    }

    @Test func savedAlbumsKeepTheirDates() async throws {
        let spotify = service { url in
            #expect(url.path() == "/v1/me/albums")
            return (#"""
            {"items": [{"added_at": "2026-12-01T00:00:00Z",
                        "album": {"id": "a", "name": "盤", "artists": [{"id": "x", "name": "人"}], "release_date": "2020-08-05"}}], "next": null}
            """#, 200)
        }
        await spotify.loadLibrary(.albums)
        let album = try #require(spotify.albums.first)
        #expect(album.dateAdded == "2026-12-01T00:00:00Z")
        #expect(album.value.content == .album(.spotify, id: "a", title: "盤"))
        #expect(album.value.subtitle == "人")
        #expect(album.value.releaseDate == "2020-08-05")
    }

    /// 読み込めなかったら理由を出し、前に読んだ一覧は消さない。読めたら理由を消す
    @Test func aFailedReloadKeepsTheList() async {
        let status = Mutex(200)
        let spotify = service { (Self.playlists($0, total: 2), status.withLock { $0 }) }
        await spotify.loadLibrary(.playlists)
        status.withLock { $0 = 500 }
        await spotify.loadLibrary(.playlists)
        #expect(spotify.playlists.count == 2)
        #expect(spotify.libraryProblem != nil)
        status.withLock { $0 = 200 }
        await spotify.loadLibrary(.playlists)
        #expect(spotify.libraryProblem == nil)
    }
}
