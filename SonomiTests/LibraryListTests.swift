import Foundation
import Synchronization
import Testing
@testable import Sonomi

/// Apple Music のライブラリの一覧（読み込み、並べ替え、検索、最近追加した項目）
@MainActor
struct LibraryListTests {
    private func service(_ answer: @escaping @Sendable (URL) throws -> String) -> AppleMusicService {
        AppleMusicService(status: .authorized, api: AppleMusicAPI(retryDelays: []) { (Data(try answer($0.url!).utf8), 200) })
    }

    private func album(_ title: String, by artist: String = "", added: String? = nil, released: String? = nil) -> LibraryEntry<CatalogCollection> {
        LibraryEntry(id: "l.\(title)", value: CatalogCollection(service: .appleMusic, kind: .album, serviceID: title, title: title,
                                                               subtitle: artist, releaseDate: released), dateAdded: added)
    }

    private func song(_ title: String, by artist: String = "", on album: String? = nil, number: Int? = nil) -> LibraryEntry<CatalogTrack> {
        LibraryEntry(id: "i.\(title)", value: CatalogTrack(service: .appleMusic, serviceID: title, title: title, artist: artist,
                                                          album: album, number: number))
    }

    // MARK: 読み込み

    @Test func albumsKeepTheirLibraryIDAndDates() async throws {
        let music = service { _ in #"""
        {"data": [{"id": "l.a", "attributes": {"name": "題", "artistName": "人", "dateAdded": "2026-12-01T00:00:00Z", "releaseDate": "2020-08-05"},
                   "relationships": {"catalog": {"data": [{"id": "12"}]}}}]}
        """# }
        await music.loadLibrary(.albums)
        let album = try #require(music.library.albums.first)
        #expect(album.id == "l.a")
        #expect(album.value.serviceID == "l.a")
        #expect(album.value.catalogID == "12")
        #expect(album.dateAdded == "2026-12-01T00:00:00Z")
        #expect(album.value.releaseDate == "2020-08-05")
    }

    /// カタログにない曲は、ライブラリの曲の ID のまま出す
    @Test func songsOutsideTheCatalogAreListed() async {
        let music = service { _ in #"""
        {"data": [
          {"id": "i.a", "attributes": {"name": "配信中", "artistName": "人", "albumName": "盤", "playParams": {"id": "i.a", "catalogId": "34"}}},
          {"id": "i.b", "attributes": {"name": "取り込んだ曲", "playParams": {"id": "i.b"}}}
        ]}
        """# }
        await music.loadLibrary(.songs)
        #expect(music.library.songs.map(\.id) == ["i.a", "i.b"])
        #expect(music.library.songs.map(\.value.serviceID) == ["34", "i.b"])
    }

    @Test func artistsUseTheirCatalogPageAndPhoto() async {
        let music = service { url in
            #expect(url.path().hasSuffix("me/library/artists"))
            return #"""
            {"data": [
              {"id": "r.a", "attributes": {"name": "人"}, "relationships": {"catalog": {"data": [
                {"id": "56", "attributes": {"artwork": {"url": "https://is1-ssl.mzstatic.com/a/{w}x{h}bb.jpg"}}}]}}},
              {"id": "r.b", "attributes": {"name": "知らない人"}}
            ]}
            """#
        }
        await music.loadLibrary(.artists)
        #expect(music.library.artists.map(\.id) == ["r.a", "r.b"])
        #expect(music.library.artists.map(\.value.serviceID) == ["56", ""])
        #expect(music.library.artists.first?.value.artworkURL?.absoluteString == "https://is1-ssl.mzstatic.com/a/400x400bb.jpg")
    }

    /// ライブラリの項目に色がなければ、カタログのものを使う
    @Test func libraryItemsUseTheBackgroundColorFromTheCatalog() async {
        let music = service { _ in #"""
        {"data": [{"id": "x", "attributes": {"name": "題", "artwork": {"url": "https://x/{w}x{h}bb.jpg"}}, "relationships": {"catalog": {"data": [
          {"id": "56", "attributes": {"artwork": {"url": "https://x/{w}x{h}bb.jpg", "bgColor": "1a2b3c"}}}]}}}]}
        """# }
        await music.loadLibrary(.albums)
        await music.loadLibrary(.artists)
        #expect(music.library.albums.first?.value.artworkColor == "1a2b3c")
        #expect(music.library.artists.first?.value.artworkColor == "1a2b3c")
    }

    @Test func anArtistsAlbumsAreReadFromTheLibrary() async throws {
        let music = service { url in
            #expect(url.path().hasSuffix("me/library/artists/r.a/albums"))
            return #"{"data": [{"id": "l.a", "attributes": {"name": "題"}}]}"#
        }
        #expect(try await music.albums(ofLibraryArtist: "r.a").map(\.id) == ["l.a"])
    }

    private nonisolated static func songs(_ url: URL, total: Int) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let offset = query.first { $0.name == "offset" }.flatMap { Int($0.value ?? "") } ?? 0
        let end = min(offset + 100, total)
        let items = (offset..<end).map { #"{"id": "i.\#($0)", "attributes": {"name": "曲"}}"# }.joined(separator: ",")
        return #"{"data": [\#(items)], "meta": {"total": \#(total)}\#(end < total ? #", "next": "/v1/next""# : "")}"#
    }

    /// 多いライブラリは何ページかを同時に読むが、並びは崩れない
    @Test func longListsStayInOrder() async {
        let music = service { Self.songs($0, total: 1230) }
        await music.loadLibrary(.songs)
        #expect(music.library.songs.map(\.id) == (0..<1230).map { "i.\($0)" })
    }

    /// 途中で失敗したら、抜けを作らず、そこまでの分と理由を出す
    @Test func aFailedPageLeavesNoGap() async {
        let music = service { url in
            if url.query()?.contains("offset=300") == true { throw URLError(.timedOut) }
            return Self.songs(url, total: 800)
        }
        await music.loadLibrary(.songs)
        #expect(music.library.songs.map(\.id) == (0..<300).map { "i.\($0)" })
        #expect(music.libraryProblem != nil)
    }

    /// 引っ張って更新したときに失敗しても、出ていた一覧は消さない
    @Test func aFailedReloadKeepsTheList() async {
        let fails = Mutex(false)
        let music = service { url in
            if fails.withLock({ $0 }) { throw URLError(.timedOut) }
            return Self.songs(url, total: 2)
        }
        await music.loadLibrary(.songs)
        fails.withLock { $0 = true }
        await music.loadLibrary(.songs)
        #expect(music.library.songs.count == 2)
    }

    // MARK: 並べ替え

    @Test func namesAreOrderedByReading() {
        let names = ["True", "荒井由実", "25時", "カササギ", "青葉市子", "ABC", "いよわ"]
        let sorted = LibraryOrder.title.sort(names.map { album($0) }).map(\.value.title)
        #expect(sorted == ["青葉市子", "荒井由実", "いよわ", "カササギ", "ABC", "True", "25時"])
    }

    @Test func albumsAreOrderedByArtistThenYear() {
        let albums = [album("二", by: "B", released: "2020"), album("三", by: "A", released: "2024-01-01"), album("一", by: "B", released: "2013-09-13")]
        #expect(LibraryOrder.artist.sort(albums).map(\.value.title) == ["三", "一", "二"])
    }

    @Test func datesAreNewestFirstAndUnknownDatesLast() {
        let albums = [album("無"), album("古", added: "2020-01-01T00:00:00Z", released: "2024"), album("新", added: "2026-01-01T00:00:00Z", released: "1999")]
        #expect(LibraryOrder.dateAdded.sort(albums).map(\.value.title) == ["新", "古", "無"])
        #expect(LibraryOrder.year.sort(albums).map(\.value.title) == ["古", "新", "無"])
    }

    @Test func songsAreOrderedByAlbumThenNumber() {
        let songs = [song("c", on: "B", number: 1), song("b", on: "A", number: 10), song("a", on: "A", number: 2)]
        #expect(LibraryOrder.album.sort(songs).map(\.value.title) == ["a", "b", "c"])
    }

    // MARK: 検索

    @Test func searchLooksAtTitleArtistAndAlbum() {
        let songs = [song("Ham", by: "ずっと真夜中でいいのに。", on: "朗らかな皮膚とて不服"), song("True", by: "Avicii")]
        #expect(songs.matching("ham").map(\.value.title) == ["Ham"])
        #expect(songs.matching("真夜中").map(\.value.title) == ["Ham"])
        #expect(songs.matching("皮膚").map(\.value.title) == ["Ham"])
        #expect(songs.matching(" ").count == 2)
    }

    // MARK: 最近追加した項目

    @Test func recentItemsMixAlbumsAndPlaylists() {
        var library = AppleMusicService.Library()
        library.albums = [album("古", added: "2025-01-01T00:00:00Z"), album("日付なし")]
        library.playlists = [LibraryEntry(id: "p.a", value: CatalogCollection(service: .appleMusic, kind: .playlist, serviceID: "p.a",
                                                                             title: "新", subtitle: ""), dateAdded: "2026-01-01T00:00:00Z")]
        #expect(library.recent(limit: 30).map(\.value.title) == ["新", "古"])
        #expect(library.recent(limit: 1).map(\.value.title) == ["新"])
    }

    // MARK: 一部の曲だけ追加したアルバム

    private var partial: CatalogCollection {
        CatalogCollection(service: .appleMusic, kind: .album, serviceID: "l.a", title: "盤", subtitle: "人", catalogID: "12")
    }

    /// 再生もキューへの追加も、ライブラリに入れた曲だけにする
    @Test func libraryAlbumsPlayOnlyTheAddedSongs() {
        let uris = SonosServiceURI.candidates(for: partial.content, account: ServiceAccount(serial: 3, desc: "")).map(\.uri)
        #expect(!uris.isEmpty)
        #expect(uris.allSatisfy { $0.contains("libraryalbum%3al.a") })
    }

    /// お気に入り・共有・アーティストのページは、カタログのアルバムで続けて使える
    @Test func libraryAlbumsKeepTheirCatalogActions() {
        #expect(CatalogItem(partial.content)?.id == "12")
        #expect(StreamingService.appleMusic.adapter.sharePage(of: partial.content, region: "JP")?.absoluteString == "https://music.apple.com/jp/album/12")
        #expect(AppRoute.artist(ofAlbum: partial) == .albumArtist(service: .appleMusic, albumID: "12"))
    }

    /// 足りない曲があるときだけ、アルバム全体を開ける
    @Test func theFullAlbumIsOfferedOnlyWhenSongsAreMissing() {
        var album = partial
        album.trackCount = 6
        #expect(album.fullAlbum(shownTracks: 2)?.serviceID == "12")
        #expect(album.fullAlbum(shownTracks: 2)?.catalogID == nil)
        #expect(album.fullAlbum(shownTracks: 6) == nil)
        #expect(partial.fullAlbum(shownTracks: 2) == nil)
    }

    // MARK: Sonos での再生

    /// 取り込んだ曲は、Sonos の一覧にあるのと同じ形（librarytrack:）で渡す
    @Test func libraryOnlySongsPlayByTheirLibraryID() throws {
        let uri = try #require(SonosServiceURI.candidates(for: .song(.appleMusic, id: "i.4YB", title: "曲"),
                                                          account: ServiceAccount(serial: 3, desc: "")).first?.uri)
        #expect(uri == "x-sonos-http:librarytrack%3ai.4YB.mp4?sid=204&flags=8232&sn=3")
    }

    /// 取り込んだ曲の ID では、カタログのページを開けない
    @Test func libraryOnlySongsDoNotOpenCatalogPagesByID() {
        let track = CatalogTrack(service: .appleMusic, serviceID: "i.4YB", title: "曲", artist: "人", album: "盤")
        #expect(AppRoute.artist(ofTrack: track, isConnected: true) == nil)
        #expect(AppRoute.album(ofTrack: track, isConnected: true) == .albumMatching(track))
        #expect(CatalogItem(track.content) == nil)
        #expect(!PlaylistAddition.canAdd(track.content))
    }

    /// 断られたアルバムは飛ばし、最初の 1 つが入ったところで再生を始める
    @Test func severalAlbumsFillTheQueue() async throws {
        var added: [String] = []
        var startedAfter: Int?
        let items = ["a", "x", "b"].map { [(uri: $0 + "1", metadata: ""), (uri: $0 + "2", metadata: "")] }
        try await SonosStore.fillQueue(items, add: { uri, _ in
            if uri.hasPrefix("x") || uri == "a1" { throw URLError(.badServerResponse) }
            added.append(uri)
        }, onFirst: { startedAfter = added.count })
        #expect(added == ["a2", "b1"])
        #expect(startedAfter == 1)
    }

    @Test func fillingTheQueueFailsWhenNothingIsAccepted() async {
        await #expect(throws: URLError.self) {
            try await SonosStore.fillQueue([[(uri: "a", metadata: "")]], add: { _, _ in throw URLError(.timedOut) })
        }
    }
}
