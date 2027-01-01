import Foundation
import Synchronization
import Testing
@testable import Sonomi

private let day: TimeInterval = 24 * 60 * 60

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

/// 呼ばれた回数と、受け取った値の記録
private final class Calls<Value: Sendable>: Sendable {
    private let values = Mutex<[Value]>([])
    var all: [Value] { values.withLock { $0 } }
    func add(_ value: Value) { values.withLock { $0.append(value) } }
}

struct RequestURLTests {
    /// URL が毎回同じでないと、サーバーが「24 時間使い回してよい」と言っている返事も使い回せない
    @Test func theSameQueryAlwaysMakesTheSameURL() {
        let queries = Set((0..<300).map { _ in
            HTTP.queryItems(["id": "1", "entity": "song", "limit": "200", "country": "jp", "lang": "ja_jp"])
                .map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        })
        #expect(queries == ["country=jp&entity=song&id=1&lang=ja_jp&limit=200"])
    }
}

struct ArtistPhotoCacheTests {
    private let artist = CatalogArtist(service: .appleMusic, serviceID: "42", name: "A", artworkURL: nil)
    private let photo = URL(string: "https://example.com/photo.jpg")!

    @Test func aPhotoIsRememberedAfterTheAppRestarts() async {
        let file = temporaryFolder().appendingPathComponent("photos.json")
        let calls = Calls<String>()
        let load: @Sendable (String) async -> ArtistPhotos.Photo?? = { [photo] id in calls.add(id); return .some(.init(url: photo)) }
        #expect(await ArtistPhotos(file: file, load: load).url(for: artist) == photo)
        #expect(await ArtistPhotos(file: file, load: load).url(for: artist) == photo)
        #expect(calls.all == ["42"])
    }

    @Test func aMissingPhotoIsLookedUpAgainTheNextDay() async {
        let file = temporaryFolder().appendingPathComponent("photos.json")
        #expect(await ArtistPhotos(file: file, load: { _ in .some(nil) }).url(for: artist) == nil)
        let later = ArtistPhotos(file: file, load: { [photo] _ in .some(.init(url: photo)) })
        #expect(await later.url(for: artist) == nil)
        #expect(await later.url(for: artist, now: Date() + 1.1 * day) == photo)
    }

    @Test func anExpiredPhotoIsUsedWhenThePageCannotBeRead() async {
        let file = temporaryFolder().appendingPathComponent("photos.json")
        _ = await ArtistPhotos(file: file, load: { [photo] _ in .some(.init(url: photo)) }).url(for: artist)
        let offline = ArtistPhotos(file: file, load: { _ in nil })
        #expect(await offline.url(for: artist, now: Date() + 31 * day) == photo)
    }

    @Test func theBackgroundColorIsRememberedToo() async {
        let file = temporaryFolder().appendingPathComponent("photos.json")
        let found = ArtistPhotos.Photo(url: photo, color: "1a2b3c")
        #expect(await ArtistPhotos(file: file, load: { _ in .some(found) }).photo(for: artist) == found)
        #expect(await ArtistPhotos(file: file, load: { _ in nil }).photo(for: artist) == found)
    }

    /// 以前の版で保存した写真には色がないので、期限の前でも一度だけ調べ直す
    @Test func photosSavedWithoutAColorAreLookedUpOnce() async throws {
        let file = temporaryFolder().appendingPathComponent("photos.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = #"{"42":{"url":"https://example.com/photo.jpg","savedAt":\#(Date().timeIntervalSinceReferenceDate)}}"#
        try Data(saved.utf8).write(to: file)
        #expect(await ArtistPhotos(file: file, load: { _ in nil }).url(for: artist) == photo)
        let found = ArtistPhotos.Photo(url: photo, color: "1a2b3c")
        #expect(await ArtistPhotos(file: file, load: { _ in .some(found) }).photo(for: artist) == found)
    }
}

struct ArtworkDiskCacheTests {
    @Test func anExpiredImageIsKeptAsAFallback() {
        let key = "test|\(UUID().uuidString)"
        let data = Data(key.utf8)
        ArtworkDiskCache.save(data, key: key)
        #expect(ArtworkDiskCache.load(key) == data)
        let later = Date() + 31 * day
        #expect(ArtworkDiskCache.load(key, now: later) == nil)
        #expect(ArtworkDiskCache.load(key, allowingExpired: true, now: later) == data)
    }

    /// 期限切れの画像を消さずに残すので、取り直したら期限も新しくならないと、開くたびに取り直してしまう
    @Test func savingAgainRenewsAnExpiredImage() throws {
        let key = "test|\(UUID().uuidString)"
        let data = Data(key.utf8)
        ArtworkDiskCache.save(data, key: key)
        try FileManager.default.setAttributes([.creationDate: Date() - 40 * day],
                                              ofItemAtPath: ArtworkDiskCache.keyFile(key).path)
        #expect(ArtworkDiskCache.load(key) == nil)
        ArtworkDiskCache.save(data, key: key)
        #expect(ArtworkDiskCache.load(key) == data)
    }
}

struct TrackNameCacheTests {
    private let query = SongQuery(title: "Arukuaround", artist: "sakanaction", album: nil, duration: 0,
                                  catalogSongID: "1")

    private func savedFile(age: TimeInterval, english: TrackNames? = TrackNames(title: "Arukuaround", artist: "sakanaction")) throws -> URL {
        let file = temporaryFolder().appendingPathComponent("names.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let match = TrackNameLocalizer.CatalogMatch(title: "アルクアラウンド", artist: "サカナクション", explicit: false,
                                                    songURL: URL(string: "https://example.com"), duration: 260,
                                                    english: english)
        let entry = TrackNameDiskCache.Entry(match: match, savedAt: Date() - age)
        try JSONEncoder().encode([TrackNameLocalizer.cacheKey(query): entry]).write(to: file)
        return file
    }

    private func catalog(_ calls: Calls<URL>, _ response: String = "", status: Int = 200) -> AppleMusicCatalog {
        AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { calls.add($0.url!); return (Data(response.utf8), status) })
    }

    @Test func anExpiredNameIsUsedWhenTheCatalogDoesNotAnswer() async throws {
        let calls = Calls<URL>()
        let localizer = TrackNameLocalizer(file: try savedFile(age: 40 * day), catalog: catalog(calls, status: 503))
        #expect(await localizer.match(query)?.title == "アルクアラウンド")
        // 古い結果をそのまま使い続けず、カタログには聞き直している
        #expect(!calls.all.isEmpty)
    }

    @Test func anExpiredNameIsReplacedWhenTheCatalogAnswers() async throws {
        let response = #"{"data":[{"id":"1","type":"songs","attributes":{"name":"新しい曲名","artistName":"B"}}]}"#
        let localizer = TrackNameLocalizer(file: try savedFile(age: 40 * day), catalog: catalog(Calls(), response))
        #expect(await localizer.match(query)?.title == "新しい曲名")
    }

    /// 以前の版で保存した（英語表記の無い）結果は調べ直し、調べ直せない間はそのまま使う
    @Test func aNameFromAnOlderVersionIsLookedUpAgain() async throws {
        let calls = Calls<URL>()
        let localizer = TrackNameLocalizer(file: try savedFile(age: day, english: nil), catalog: catalog(calls, status: 503))
        #expect(await localizer.match(query)?.title == "アルクアラウンド")
        #expect(!calls.all.isEmpty)
    }

    @Test func aFreshNameNeedsNoRequest() async throws {
        let calls = Calls<URL>()
        let localizer = TrackNameLocalizer(file: try savedFile(age: 10 * day), catalog: catalog(calls, status: 503))
        #expect(await localizer.match(query)?.title == "アルクアラウンド")
        #expect(calls.all.isEmpty)
    }
}

@MainActor
struct ExpiredLyricsTests {
    private let query = SongQuery(title: "Song", artist: "Artist", album: "Album", duration: 200, catalogSongID: nil)
    private let old = LyricsStore.State.synced([LyricLine(id: 0, time: 1, text: "old")])
    private let new = LyricsStore.State.synced([LyricLine(id: 0, time: 1, text: "new")])

    /// 歌詞を保存し、保存した日時を `age` 秒前にする
    private func disk(age: TimeInterval, _ state: LyricsStore.State) async throws -> LyricsDiskCache {
        let folder = temporaryFolder()
        let disk = LyricsDiskCache(directory: folder)
        await disk.save(LyricsStore.diskKey(LyricsStore.key(query)), state: state, source: .lyricsDB)
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        var entry = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        entry["savedAt"] = (Date() - age).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: entry).write(to: file)
        return disk
    }

    private func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func expiredLyricsStayWhenNothingBetterCanBeFetched() async throws {
        let calls = Calls<String>()
        let store = LyricsStore(disk: try await disk(age: 40 * day, old), lookup: { query, _ in
            calls.add(query.title)
            return (.failed, nil, false)
        })
        store.load(query)
        await wait { !calls.all.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.all == ["Song"])
        #expect(store.state == old)
        #expect(store.source == .lyricsDB)
    }

    @Test func expiredLyricsAreShownWhileFetchingAndThenReplaced() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let store = LyricsStore(disk: try await disk(age: 40 * day, old), lookup: { [new] _, interim in
            interim?(.plain(["interim"]), .lrcRed)
            for await _ in gate { break }
            return (new, .lrcRed, true)
        })
        store.load(query)
        await wait { store.state == old }
        try await Task.sleep(for: .milliseconds(50))
        // 途中経過では置き換えない
        #expect(store.state == old)
        open.yield()
        await wait { store.state == new }
        #expect(store.state == new)
    }

    /// 「見つからない」は、あとから歌詞が追加されたかもしれないので、期限が切れたら使わない
    @Test func anExpiredMissIsNeverShown() async throws {
        let disk = try await disk(age: 2 * day, .notFound)
        #expect(await disk.load(LyricsStore.diskKey(LyricsStore.key(query)), allowingExpired: true) == nil)
    }

    /// 順番が下がった取得元の歌詞は、期限切れとしても出さない
    @Test func lyricsFromALoweredSourceAreNotAFallback() async throws {
        let folder = temporaryFolder()
        let disk = LyricsDiskCache(directory: folder)
        await disk.save("a", state: old, source: .liriqoKuGou)
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        var entry = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        entry["savedAt"] = Date(timeIntervalSince1970: 1_797_897_600).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: entry).write(to: file)
        #expect(await disk.load("a", allowingExpired: true) == nil)
    }

    /// 均等に割った単語をすべて行単位にしていたころの LyricsDB の歌詞は、行の短い曲かもしれないので探し直す。
    /// 単語単位の歌詞と、ほかの取得元の歌詞は、変わらないので使い続ける
    @Test func lineTimedLyricsDBFromBeforeShortEvenSplitsIsLookedUpAgain() async throws {
        let words = LyricsStore.State.synced([LyricLine(id: 0, time: 1, text: "a", words: [LyricWord(start: 1, end: 2, text: "a")])])
        func loads(_ state: LyricsStore.State, _ source: LyricsSource, savedBefore: Bool) async throws -> Bool {
            let folder = temporaryFolder()
            let disk = LyricsDiskCache(directory: folder)
            await disk.save("a", state: state, source: source)
            if savedBefore {
                let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
                var entry = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                entry["keepsShortEvenSplits"] = nil
                try JSONSerialization.data(withJSONObject: entry).write(to: file)
            }
            return await disk.load("a") != nil
        }
        #expect(try await !loads(old, .lyricsDB, savedBefore: true))
        #expect(try await loads(old, .lyricsDB, savedBefore: false))
        #expect(try await loads(words, .lyricsDB, savedBefore: true))
        #expect(try await loads(old, .lrclib, savedBefore: true))
    }

    /// アプリを開いたままでも、「見つからない」は 1 日たてば探し直す（メモリに覚えたままにしない）
    @Test func aMissIsLookedUpAgainWithoutRestarting() async throws {
        let calls = Calls<String>()
        let folder = temporaryFolder()
        let store = LyricsStore(disk: LyricsDiskCache(directory: folder), lookup: { query, _ in
            calls.add(query.title)
            return (.notFound, nil, true)
        })
        store.load(query)
        await wait { store.state == .notFound }
        try await Task.sleep(for: .milliseconds(100))
        // 1 日たったことにする
        try FileManager.default.removeItem(at: folder)
        store.load(SongQuery(title: "Other", artist: "B", album: nil, duration: 100, catalogSongID: nil))
        await wait { calls.all.count == 2 }
        store.load(query)
        await wait { calls.all.count == 3 }
        #expect(calls.all == ["Song", "Other", "Song"])
    }
}
