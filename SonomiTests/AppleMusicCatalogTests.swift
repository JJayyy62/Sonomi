import Foundation
import Synchronization
import Testing
@testable import Sonomi

private final class Log: Sendable {
    private let values = Mutex<[URL]>([])
    var all: [URL] { values.withLock { $0 } }
    /// 何回目の問い合わせか（0 から）
    func add(_ url: URL) -> Int { values.withLock { $0.append(url); return $0.count - 1 } }
}

struct AppleMusicAPITests {
    /// 中身の無い 401 を「見つからない」と取り違えず、試し直す
    @Test func anEmptyRejectionIsTriedAgain() async throws {
        let log = Log()
        let api = AppleMusicAPI(retryDelays: [.zero, .zero]) { request in
            log.add(request.url!) < 2 ? (Data(), 401) : (Data("ok".utf8), 200)
        }
        #expect(try await api.data("x") == Data("ok".utf8))
        #expect(log.all.count == 3)
    }

    @Test func givesUpAfterTheLastTry() async {
        let log = Log()
        let api = AppleMusicAPI(retryDelays: [.zero]) { request in _ = log.add(request.url!); return (Data(), 401) }
        await #expect(throws: AppleMusicAPI.Failure.self) { try await api.data("x") }
        #expect(log.all.count == 2)
    }

    @Test func aMissingItemIsNotTriedAgain() async throws {
        let log = Log()
        let catalog = AppleMusicCatalog(api: AppleMusicAPI(retryDelays: [.zero]) { request in
            _ = log.add(request.url!); return (Data("{}".utf8), 404)
        })
        #expect(try await catalog.song("1", language: "ja") == nil)
        #expect(log.all.count == 1)
    }

    @Test func plusSignsAreKept() {
        #expect(AppleMusicAPI.url("search", ["term": "A+B C"]).absoluteString.hasSuffix("search?term=A%2BB%20C"))
    }
}

struct AppleMusicCatalogTests {
    /// トップソングは Apple の人気順のまま、100 位まで取る
    @Test func topSongsKeepTheRanking() async throws {
        let catalog = AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { request in
            #expect(request.url!.path().hasSuffix("/artists/9/view/top-songs"))
            #expect(request.url!.query()!.contains("limit=100"))
            let items = [3, 1, 2].map { #"{"id":"\#($0)","type":"songs","attributes":{"name":"n","artistName":"a"}}"# }
            return (Data("{\"data\":[\(items.joined(separator: ","))]}".utf8), 200)
        })
        #expect(try await catalog.topSongs("9").map(\.serviceID) == ["3", "1", "2"])
    }

    /// アルバムの曲目は最後のページまで読み、ミュージックビデオは除く
    @Test func albumTracksAreReadToTheEnd() async throws {
        let catalog = AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { request in
            let isFirst = request.url!.query()!.contains("offset=0")
            func item(_ id: Int, _ type: String) -> String {
                #"{"id":"\#(id)","type":"\#(type)","attributes":{"name":"n\#(id)","artistName":"a","durationInMillis":1500,"contentRating":"explicit","trackNumber":\#(id),"artwork":{"url":"https://x/{w}x{h}bb.jpg"}}}"#
            }
            return (Data((isFirst ? "{\"next\":\"/v1/more\",\"data\":[\(item(1, "songs")),\(item(2, "music-videos"))]}"
                                  : "{\"data\":[\(item(3, "songs"))]}").utf8), 200)
        })
        let tracks = try await catalog.albumTracks("9")
        #expect(tracks.map(\.serviceID) == ["1", "3"])
        #expect(tracks.first?.albumID == "9")
        #expect(tracks.first?.explicit == true)
        #expect(tracks.first?.duration == 1.5)
        #expect(tracks.first?.artworkURL?.absoluteString == "https://x/600x600bb.jpg")
    }
}

/// Sonos が返すローマ字の曲名から、カタログの曲を選ぶ
struct SongMatchingTests {
    private typealias Candidate = TrackNameLocalizer.Candidate

    private func song(_ id: String, _ name: String, _ artist: String, _ album: String, _ seconds: Double) -> AppleMusicCatalog.Song {
        AppleMusicCatalog.Song(id: id, type: "songs", attributes: .init(name: name, artistName: artist, albumName: album,
                                                                        durationInMillis: Int(seconds * 1000)))
    }
    private func best(_ found: [Candidate], _ title: String, _ artist: String, _ album: String?, _ seconds: Double) -> String? {
        TrackNameLocalizer.best(of: found, for: SongQuery(title: title, artist: artist, album: album, duration: seconds))?.id
    }

    /// 曲名は日本語で、アーティスト名だけローマ字のことがある
    @Test func titleAndArtistMayBeInDifferentLanguages() {
        let found = Candidate.joining(local: [song("1", "決戦の日", "神聖かまってちゃん", "ツン×デレ", 215.7)],
                                      english: [song("1", "Kessen No Hi", "Shinsei kamattechan", "Tsundere", 215.7)])
        #expect(found.count == 1)
        #expect(best(found, "Kessen No Hi", "Shinsei kamattechan", "Tsundere", 215) == "1")
        #expect(best(found, "決戦の日", "Shinsei kamattechan", nil, 215) == "1")
        #expect(best(found, "決戦の日", "別の人", nil, 215) == nil)
        #expect(best(found, "別の曲", "Shinsei kamattechan", "Tsundere", 215) == nil)
    }

    /// シングルとアルバムの両方にある曲は、再生元が示すアルバムの版を選ぶ
    @Test func prefersTheAlbumBeingPlayed() {
        let songs = [song("1", "Hey phone", "Peterparker69 & Yojiro Noda", "Hey phone - Single", 204),
                     song("2", "Hey phone", "Peterparker69 & Yojiro Noda", "yo,", 203.4)]
        let found = Candidate.joining(local: [], english: songs)
        #expect(best(found, "Hey phone", "Peterparker69, Yojiro Noda", "yo,", 203) == "2")
        #expect(best(found, "Hey phone", "Peterparker69", "Hey phone - Single", 204) == "1")
        #expect(best(found, "Hey phone", "Peterparker69", "Other", 204) == "1")
    }

    /// 長さが違う同じ名前の曲は、アルバムまで合うときだけ使う
    @Test func aDifferentLengthNeedsTheSameAlbum() {
        let found = Candidate.joining(local: [], english: [song("1", "Song", "A", "Album", 263)])
        #expect(best(found, "Song", "A", "Album", 256) == "1")
        #expect(best(found, "Song", "A", "Live", 256) == nil)
        #expect(best(found, "Song", "A", nil, 256) == nil)
    }

    /// 曲名の書き方が違っても、アルバムの中で長さの合う曲がひとつだけなら、その曲
    @Test func findsTheOnlySongOfThatLengthInTheAlbum() {
        let found = Candidate.joining(local: [], english: [song("1", "Fastening", "Z", "H", 214), song("2", "Ham", "Z", "H", 220),
                                                           song("3", "Milabo", "Z", "H", 267), song("4", "JK", "Z", "H", 268)])
        func pick(_ title: String, _ seconds: Double) -> String? {
            TrackNameLocalizer.track(in: found, for: SongQuery(title: title, artist: "Z", album: "H", duration: seconds))?.id
        }
        #expect(pick("Teiketsu Volt", 214) == "1")
        #expect(pick("Ham", 0) == "2")
        #expect(pick("?", 267) == nil)
    }

    /// 1 回の照合で、日本語表記・英語表記・ISRC がそろう
    @Test func oneLookupGivesBothNamesAndTheISRC() async {
        let catalog = AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { request in
            let english = request.url!.query()!.contains("l=en-US")
            let name = english ? "Arukuaround" : "アルクアラウンド", artist = english ? "sakanaction" : "サカナクション"
            return (Data(#"{"results":{"songs":{"data":[{"id":"7","type":"songs","attributes":{"name":"\#(name)","artistName":"\#(artist)","albumName":"kikUUiki","durationInMillis":263234,"isrc":"JPVI00942350"}}]}}}"#.utf8), 200)
        })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let localizer = TrackNameLocalizer(file: file, catalog: catalog)
        let match = await localizer.match(SongQuery(title: "Arukuaround", artist: "sakanaction", album: "kikUUiki", duration: 263))
        #expect(match?.isrc == "JPVI00942350")
        #expect(match?.english?.title == "Arukuaround")
        #expect(match?.title == (AppleMusicCatalog.language == "ja" ? "アルクアラウンド" : "Arukuaround"))
    }

    /// 調べられなかったときは「見つからない」と覚えず、あとで調べ直す
    @Test func aFailedLookupStaysPending() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let localizer = TrackNameLocalizer(file: file, catalog: AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { _ in (Data(), 401) }))
        let query = SongQuery(title: "Song", artist: "A")
        #expect(await localizer.match(query) == nil)
        #expect(await localizer.isPending(query))
        #expect(await localizer.alternateNames(query) == nil)
    }

    /// 許可していないときは、別の表記が無いものとして歌詞を探し終える。許可したら使えるよう、結果は覚えない
    @Test func withoutPermissionLyricsAreStillFinished() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let localizer = TrackNameLocalizer(file: file, catalog: AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { _ in
            throw AppleMusicAPI.Failure.notAuthorized
        }))
        let query = SongQuery(title: "Song", artist: "A")
        #expect(await localizer.alternateNames(query) == [])
        #expect(await localizer.isPending(query))
    }
}

/// 歌詞を探すときの ISRC
struct OfficialISRCTests {
    private func match(album: String, _ seconds: Double) -> TrackNameLocalizer.CatalogMatch {
        TrackNameLocalizer.CatalogMatch(title: "夜に駆ける", artist: "YOASOBI", album: album, duration: seconds, isrc: "JPP301900716")
    }

    /// 曲名で見つけた曲の ISRC は、アルバムも長さも合うときだけ使う
    @Test func isUsedOnlyForTheSameRecording() {
        func isrc(_ found: TrackNameLocalizer.CatalogMatch, id: String? = nil) -> String? {
            PlayingRecording(title: "夜に駆ける", artist: "YOASOBI", album: "THE BOOK", duration: 258, match: found, catalogSongID: id).isrc
        }
        #expect(isrc(match(album: "THE BOOK", 258.84)) == "JPP301900716")
        #expect(isrc(match(album: "夜に駆ける - Single", 261.013)) == nil)
        #expect(isrc(match(album: "THE BOOK", 258.84), id: "1542182776") == "JPP301900716")
    }

    @Test func comesBeforeGuesses() {
        let guesses = [ISRCResolver.Candidate(isrc: "A", evidence: .exact, lengthMatches: true),
                       ISRCResolver.Candidate(isrc: "B", evidence: .labels, lengthMatches: true)]
        #expect(ISRCResolver.preferring("B", in: guesses, lengthMatches: false) == [guesses[1], guesses[0]])
        #expect(ISRCResolver.preferring("C", in: guesses, lengthMatches: false).map(\.isrc) == ["C", "A", "B"])
        #expect(ISRCResolver.preferring(nil, in: guesses, lengthMatches: false) == guesses)
    }
}

/// アルバム・プレイリストのページの上に出す情報
struct CollectionDetailsTests {
    private func catalog(_ attributes: String) -> AppleMusicCatalog {
        AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { _ in
            (Data(#"{"data":[{"id":"9","type":"x","attributes":\#(attributes)}]}"#.utf8), 200)
        })
    }

    @Test func albumsShowTheArtistYearAndQuality() async throws {
        let details = try await catalog(#"{"name":"Lemon - Single","artistName":"米津玄師","genreNames":["J-Pop","ミュージック"],"releaseDate":"2018-03-14","trackCount":3,"audioVariants":["dolby-atmos","hi-res-lossless","lossless","lossy-stereo"],"artwork":{"url":"https://x/{w}x{h}bb.jpg"}}"#).albumDetails("9")
        #expect(details.collection.title == "Lemon - Single")
        #expect(details.collection.subtitle == "米津玄師")
        #expect(details.collection.detail == "J-Pop · 2018年")
        #expect(details.collection.artworkURL?.absoluteString == "https://x/600x600bb.jpg")
        #expect(details.badges == [.dolbyAtmos, .hiResLossless])
    }

    /// ページの背景に、Apple Music が決めた色を使う
    @Test func detailsIncludeTheBackgroundColor() async throws {
        let catalog = catalog(#"{"name":"n","artistName":"a","artwork":{"url":"https://x/{w}x{h}bb.jpg","bgColor":"1a2b3c"}}"#)
        #expect(try await catalog.albumDetails("9").collection.artworkColor == "1a2b3c")
        #expect(try await catalog.playlistDetails("pl.1").collection.artworkColor == "1a2b3c")
        #expect(try await catalog.artistPhoto("9")?.color == "1a2b3c")
    }

    @Test func playlistsShowTheCurator() async throws {
        let details = try await catalog(#"{"name":"トゥデイズ ヒッツ","curatorName":"Apple Musicヒッツ"}"#).playlistDetails("pl.1")
        #expect(details.collection.subtitle == "Apple Musicヒッツ")
        #expect(details.badges.isEmpty)
    }
}

/// アルバムのページの解説文と、曲の下の棚
struct AlbumExtrasTests {
    private func album(_ id: String, _ date: String, extra: String = "") -> String {
        #"{"id":"\#(id)","type":"albums","attributes":{"name":"n\#(id)","artistName":"a","releaseDate":"\#(date)"}\#(extra)}"#
    }

    private func catalog(artistName: String? = "人", otherVersions: String = "", artistAlbums: String?) -> AppleMusicCatalog {
        let artists = artistName.map { #"{"id":"7","type":"artists","attributes":{"name":"\#($0)"}}"# } ?? ""
        let extra = #","relationships":{"artists":{"data":[\#(artists)]}},"views":{"other-versions":{"data":[\#(otherVersions)]}}"#
        let page = album("9", "2020", extra: extra)
        return AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { request in
            if request.url!.path().hasSuffix("/artists/7/albums") {
                return artistAlbums.map { (Data("{\"data\":[\($0)]}".utf8), 200) } ?? (Data(), 500)
            }
            #expect(request.url!.path().hasSuffix("/albums/9"))
            #expect(request.url!.query()!.contains("views=other-versions"))
            return (Data("{\"data\":[\(page)]}".utf8), 200)
        })
    }

    /// このアルバムと別バージョンは「その他の作品」に出さず、新しい順に並べる
    @Test func otherWorksLeaveOutThisAlbumAndItsVersions() async throws {
        let all = [("1", "2018"), ("9", "2020"), ("8", "2021"), ("2", "2023")].map { album($0.0, $0.1) }.joined(separator: ",")
        let extras = try await catalog(otherVersions: album("8", "2021"), artistAlbums: all).albumExtras("9")
        #expect(extras.otherVersions.map(\.serviceID) == ["8"])
        #expect(extras.artist?.name == "人")
        #expect(extras.moreByArtist.map(\.serviceID) == ["2", "1"])
    }

    /// アーティストの作品を調べられなくても、別バージョンは出す
    @Test func otherVersionsAreShownWithoutTheArtistsAlbums() async throws {
        let failed = try await catalog(otherVersions: album("8", "2021"), artistAlbums: nil).albumExtras("9")
        #expect(failed.otherVersions.map(\.serviceID) == ["8"])
        #expect(failed.moreByArtist.isEmpty)
        // コンピレーションにはアーティストがない
        let compilation = try await catalog(artistName: nil, otherVersions: album("8", "2021"), artistAlbums: nil).albumExtras("9")
        #expect(compilation.otherVersions.map(\.serviceID) == ["8"])
    }

    /// 長い解説文があればそれを、なければ短いものを使う
    @Test func albumsShowTheLongerNotes() async throws {
        func notes(_ json: String) async throws -> String? {
            try await AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { _ in
                (Data(#"{"data":[{"id":"9","type":"albums","attributes":{"name":"n","artistName":"a"\#(json)}}]}"#.utf8), 200)
            }).albumDetails("9").notes
        }
        #expect(try await notes(#","editorialNotes":{"short":"短い","standard":"長い"}"#) == "長い")
        #expect(try await notes(#","editorialNotes":{"short":"短い"}"#) == "短い")
        #expect(try await notes("") == nil)
    }

    @Test func notesHaveNoMarkup() {
        #expect(AppleMusicCatalog.plainNotes("<i>OK</i> &amp; <b>R&#39;B</b><br />次の行\n\n最後 ") == "OK & R'B\n次の行\n\n最後")
        #expect(AppleMusicCatalog.plainNotes("3 < 5 &lt;3") == "3 < 5 <3")
        #expect(AppleMusicCatalog.plainNotes("&amp;lt;") == "&lt;")
        #expect(AppleMusicCatalog.plainNotes(" <br>") == nil)
        #expect(AppleMusicCatalog.plainNotes(nil) == nil)
    }
}

/// 歌詞を探すときの、カタログでの録音探し
struct RecordingCatalogTests {
    private let playing = PlayingRecording(title: "アルクアラウンド", artist: "サカナクション", album: "kikUUiki", duration: 263)

    private func song(_ isrc: String, _ album: String) -> String {
        #"{"id":"\#(album)","type":"songs","attributes":{"name":"アルクアラウンド","artistName":"サカナクション","albumName":"\#(album)","durationInMillis":263234,"isrc":"\#(isrc)"}}"#
    }

    /// 1 つの ISRC について、収録したアルバムの数だけ説明が分かる。まとめて 1 回で聞く
    @Test func oneRequestDescribesEveryRelease() async {
        let log = Log()
        let songs = [song("A", "kikUUiki"), song("A", "魚図鑑"), song("B", "kikUUiki")].joined(separator: ",")
        let catalog = RecordingCatalog(catalog: AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { request in
            _ = log.add(request.url!); return (Data("{\"data\":[\(songs)]}".utf8), 200)
        }))
        let found = await catalog.recordings(["A", "B"])
        #expect(log.all.count == 1)
        #expect(found["A"]?.compactMap(\.album) == ["kikUUiki", "魚図鑑"])
        #expect(found["B"]?.count == 1)
        #expect(await ISRCResolver.confirm(isrc: "A", playing, catalog: catalog))
        #expect(await !ISRCResolver.confirm(isrc: "C", playing, catalog: catalog))
    }

    /// 探せなかったことと、見つからなかったことを区別する
    @Test func aFailedSearchIsNotAnEmptyOne() async {
        func catalog(_ body: String, _ status: Int) -> RecordingCatalog {
            RecordingCatalog(catalog: AppleMusicCatalog(api: AppleMusicAPI(retryDelays: []) { _ in (Data(body.utf8), status) }))
        }
        #expect(await catalog("", 401).search(playing) == nil)
        #expect(await catalog(#"{"results":{}}"#, 200).search(playing)?.isEmpty == true)
        #expect(await catalog("{\"results\":{\"songs\":{\"data\":[\(song("A", "kikUUiki"))]}}}", 200).search(playing)?.first?.0 == "A")
    }
}
