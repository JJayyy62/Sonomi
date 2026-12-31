import Foundation
import Synchronization
import Testing
@testable import Sonomi

/// Apple Music の動くジャケット
struct MotionArtworkTests {
    private let master = URL(string: "https://mvod.itunes.apple.com/a/b/P1_default.m3u8")!
    private var masterText: String {
        func variant(_ codec: String, _ side: Int, _ bandwidth: Int, _ name: String) -> String {
            """
            #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=\(bandwidth),_AVG-BANDWIDTH=\(bandwidth),BANDWIDTH=\(bandwidth + 9),CODECS="\(codec)",RESOLUTION=\(side)x\(side)
            https://mvod.itunes.apple.com/a/b/\(name).m3u8
            """
        }
        return """
        #EXTM3U
        #EXT-X-I-FRAME-STREAM-INF:AVERAGE-BANDWIDTH=9,CODECS="hvc1.2",RESOLUTION=1080x1080,URI="https://mvod.itunes.apple.com/a/b/iframes.m3u8"
        \(variant("avc1.64001f", 1080, 3_900_000, "avc1080"))
        \(variant("hvc1.2.2", 768, 1_800_000, "hevc768"))
        \(variant("hvc1.2.2", 1080, 4_700_000, "hevc1080high"))
        \(variant("hvc1.2.2", 1080, 3_300_000, "hevc1080"))
        \(variant("hvc1.2.2", 2160, 25_000_000, "hevc2160"))
        """
    }
    private let variantText = """
        #EXTM3U
        #EXT-X-MAP:URI="P1_1080x1080-.mp4",BYTERANGE="966@0"
        #EXTINF:3.7,
        """

    // MARK: 映像を選ぶ

    /// 元の映像は 90MB を超えることもあるので、画面の大きさに足りる中でいちばん軽いものを使う
    @Test func theLightestSharpEnoughVideoIsChosen() {
        #expect(MotionArtwork.variant(in: masterText, at: master)?.lastPathComponent == "hevc1080.m3u8")
    }

    @Test func aSmallVideoIsUsedWhenThereIsNothingSharper() {
        let small = masterText.split(separator: "\n").prefix(6).joined(separator: "\n")
            .replacingOccurrences(of: "1080x1080", with: "480x480")
        #expect(MotionArtwork.variant(in: small, at: master)?.lastPathComponent == "hevc768.m3u8")
    }

    @Test func theVideoFileComesFromThePlaylist() {
        let playlist = URL(string: "https://mvod.itunes.apple.com/a/b/hevc1080.m3u8")!
        #expect(MotionArtwork.file(in: variantText, at: playlist)?.absoluteString
            == "https://mvod.itunes.apple.com/a/b/P1_1080x1080-.mp4")
    }

    /// 映像の場所は LyricsDB から来るので、Apple 以外のサーバーには取りに行かない
    @Test func onlyAppleServersAreContacted() {
        let evil = masterText.replacingOccurrences(of: "mvod.itunes.apple.com", with: "itunes.apple.com.example.com")
        #expect(MotionArtwork.variant(in: evil, at: master) == nil)
        #expect(MotionArtwork.file(in: variantText.replacingOccurrences(of: "P1_", with: "http://mvod.itunes.apple.com/P1_"),
                                   at: master) == nil)
    }

    // MARK: 別のアルバムの映像を出さない

    private func track(id: String? = "1", album: String? = "Future Nostalgia",
                       video: String? = "https://mvod.itunes.apple.com/a/b/P1_default.m3u8") -> LyricsDBClient.Track {
        LyricsDBClient.Track(id: "x", isrc: nil, appleMusicId: id, title: "Levitating", artists: ["Dua Lipa"], album: album,
                             durationMs: nil, hasLyrics: true, artwork: .init(squareHlsUrl: video))
    }

    @Test func theVideoMustBelongToThePlayingAlbum() {
        #expect(MotionArtwork.belongs(track(album: "別名"), catalogID: "1", albums: []))
        #expect(MotionArtwork.belongs(track(id: "2"), catalogID: "1", albums: ["Future Nostalgia"]))
        #expect(!MotionArtwork.belongs(track(id: "2", album: "Club Future Nostalgia"), catalogID: "1", albums: ["Future Nostalgia"]))
        #expect(!MotionArtwork.belongs(track(id: "2", album: nil), catalogID: "1", albums: ["Future Nostalgia"]))
    }

    // MARK: 保存

    private final class Log: Sendable {
        private let calls = Mutex<[String]>([])
        var all: [String] { calls.withLock { $0 } }
        func add(_ call: String) { calls.withLock { $0.append(call) } }
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func artwork(_ log: Log, in folder: URL, track: LyricsDBClient.Track?, fails: Bool = false) -> MotionArtwork {
        MotionArtwork(directory: folder, sources: .init(
            track: { id in
                log.add("track \(id)")
                if fails { throw URLError(.timedOut) }
                return track
            },
            playlist: { [masterText, variantText] url in
                log.add("playlist")
                return url.lastPathComponent == "P1_default.m3u8" ? masterText : variantText
            },
            download: { url in
                log.add("download")
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(url.lastPathComponent.utf8).write(to: file)
                return file
            }))
    }

    @Test func aVideoIsDownloadedOnceAndKeptAfterARestart() async throws {
        let log = Log(), folder = folder()
        let first = try #require(await artwork(log, in: folder, track: track()).video(catalogID: "1", albums: []))
        #expect(try Data(contentsOf: first) == Data("P1_1080x1080-.mp4".utf8))
        #expect(log.all == ["track 1", "playlist", "playlist", "download"])
        #expect(await artwork(log, in: folder, track: nil).video(catalogID: "1", albums: []) == first)
        #expect(log.all.count == 4)
    }

    @Test func aSongWithoutAVideoIsNotAskedAboutAgainForAWeek() async {
        let log = Log(), artwork = artwork(log, in: folder(), track: track(video: nil))
        #expect(await artwork.video(catalogID: "1", albums: []) == nil)
        #expect(await artwork.video(catalogID: "1", albums: []) == nil)
        #expect(log.all == ["track 1"])
        _ = await artwork.video(catalogID: "1", albums: [], now: Date() + 8 * 24 * 60 * 60)
        #expect(log.all.count == 2)
    }

    @Test func aFailedLookupIsTriedAgain() async {
        let log = Log(), artwork = artwork(log, in: folder(), track: track(), fails: true)
        _ = await artwork.video(catalogID: "1", albums: [])
        _ = await artwork.video(catalogID: "1", albums: [])
        #expect(log.all == ["track 1", "track 1"])
    }

    /// 歌詞を探したときに分かった映像は、もう一度聞かずに使う
    @Test func aVideoFoundWithTheLyricsNeedsNoLookup() async {
        let log = Log(), artwork = artwork(log, in: folder(), track: nil)
        await artwork.remember(track(), catalogID: "1", albums: [])
        #expect(await artwork.video(catalogID: "1", albums: []) != nil)
        #expect(log.all == ["playlist", "playlist", "download"])
    }

    @Test func cachedOnlyNeverUsesTheNetwork() async {
        let log = Log(), artwork = artwork(log, in: folder(), track: track())
        #expect(await artwork.video(catalogID: "1", albums: [], cachedOnly: true) == nil)
        #expect(log.all.isEmpty)
    }

    @Test func theOldestVideosAreRemovedFirst() async throws {
        let folder = folder(), artwork = artwork(Log(), in: folder, track: nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, name) in ["old", "middle", "new"].enumerated() {
            let file = folder.appendingPathComponent(name + ".mp4")
            try Data(count: 100).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date() - Double(10 - index) * 60], ofItemAtPath: file.path)
        }
        await artwork.trim(to: 200)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mp4") }.sorted()
        #expect(left == ["middle.mp4", "new.mp4"])
    }
}
