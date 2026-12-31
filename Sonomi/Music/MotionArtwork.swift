import CryptoKit
import Foundation

/// Apple Music の動くジャケット（正方形の短い映像）。どの曲にあるかは LyricsDB で調べ、映像は Apple のサーバーから取る。
///
/// - 元の映像は 90MB を超えることもあるので、画面の大きさに足りる中でいちばん軽いもの（10MB ほど）を選ぶ
/// - 映像は端末に保存し、繰り返しも次に再生するときも通信しない。合計が 200MB を超えたら、使っていないものから消す
/// - 映像が無い曲は 7 日間、ある曲は 30 日間、調べた結果を覚えておく
actor MotionArtwork {
    static let shared = MotionArtwork(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MotionArtwork", isDirectory: true),
        sources: .network)
    /// 設定の「動くジャケット」
    static let enabledKey = "motionArtworkEnabled"

    /// 通信（テストで差し替えるため）
    struct Sources: Sendable {
        /// 登録されている曲。無ければ nil
        var track: @Sendable (_ appleMusicID: String) async throws -> LyricsDBClient.Track?
        var playlist: @Sendable (URL) async throws -> String
        /// 取ってきたファイルの場所
        var download: @Sendable (URL) async throws -> URL

        static let network = Sources(
            track: { try await LyricsDBClient.track(platform: "apple", id: $0) },
            playlist: { url in
                let (data, response) = try await URLSession.shared.data(for: request(url))
                guard response.httpStatus == 200 else { throw URLError(.badServerResponse) }
                return String(decoding: data, as: UTF8.self)
            },
            download: { url in
                let (file, response) = try await URLSession.shared.download(for: request(url))
                guard response.httpStatus == 200 else { throw URLError(.badServerResponse) }
                return file
            })

        /// 飾りなので、モバイル通信や省データモードでは取らない
        private static func request(_ url: URL) -> URLRequest {
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
            return request
        }
    }

    private struct Entry: Codable {
        /// 映像の一覧（HLS）。無い曲では nil
        var playlist: URL?
        var savedAt: Date
        func isFresh(_ now: Date) -> Bool {
            now.timeIntervalSince(savedAt) < (playlist == nil ? 7 : 30) * 24 * 60 * 60
        }
    }

    private static let maxBytes = 200 * 1024 * 1024
    private let directory: URL
    private let sources: Sources
    /// Apple Music の曲 ID → 調べた結果
    private lazy var entries: [String: Entry] = (try? Data(contentsOf: index))
        .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    private var index: URL { directory.appendingPathComponent("index.json") }

    init(directory: URL, sources: Sources) {
        self.directory = directory
        self.sources = sources
    }

    // MARK: 曲の映像

    /// 再生中の曲の映像（端末に保存したファイル）。無ければ nil
    /// - Parameter cachedOnly: 保存してあるときだけ返し、通信しない
    func video(for query: SongQuery, cachedOnly: Bool = false) async -> URL? {
        let match = await TrackNameLocalizer.shared.match(query)
        let playing = PlayingRecording(title: query.title, artist: query.artist, album: query.album ?? "",
                                       duration: query.duration, match: match, catalogSongID: query.catalogSongID)
        guard let id = playing.catalogID, !Task.isCancelled else { return nil }
        return await video(catalogID: id, albums: playing.albums, cachedOnly: cachedOnly)
    }

    func video(catalogID: String, albums: [String], cachedOnly: Bool = false, now: Date = Date()) async -> URL? {
        if entries[catalogID]?.isFresh(now) != true {
            guard !cachedOnly else { return nil }
            let track: LyricsDBClient.Track?
            do { track = try await sources.track(catalogID) } catch { return nil }
            // 登録の無い曲も「映像なし」として覚える。調べている間に歌詞の側で見つかっていれば、そちらを使う
            if entries[catalogID]?.isFresh(now) != true {
                save(track.flatMap { Self.belongs($0, catalogID: catalogID, albums: albums) ? Self.playlist(of: $0) : nil },
                     for: catalogID, now: now)
            }
        }
        guard let playlist = entries[catalogID]?.playlist else { return nil }
        let name = SHA256.hash(data: Data(playlist.absoluteString.utf8)).hexString
        let saved = directory.appendingPathComponent(name).appendingPathExtension("mp4")
        if FileManager.default.fileExists(atPath: saved.path) {
            // 最後に使った日時（古いものから消すときの順番に使う）
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: saved.path)
            return saved
        }
        guard !cachedOnly else { return nil }
        do {
            guard let variant = Self.variant(in: try await sources.playlist(playlist), at: playlist),
                  let remote = Self.file(in: try await sources.playlist(variant), at: variant) else { return nil }
            let file = try await sources.download(remote)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: saved.path) { return saved }
            try FileManager.default.moveItem(at: file, to: saved)
            trim(to: Self.maxBytes)
            return saved
        } catch {
            return nil
        }
    }

    /// 歌詞を探したときに見つかった曲の映像を覚えておく（同じ曲をもう一度問い合わせないため）
    func remember(_ track: LyricsDBClient.Track, catalogID: String?, albums: [String], now: Date = Date()) {
        guard let catalogID, Self.belongs(track, catalogID: catalogID, albums: albums) else { return }
        save(Self.playlist(of: track), for: catalogID, now: now)
    }

    private func save(_ playlist: URL?, for catalogID: String, now: Date) {
        entries[catalogID] = Entry(playlist: playlist, savedAt: now)
        entries = entries.filter { $0.value.isFresh(now) }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: index, options: .atomic)
    }

    /// 再生中のアルバムの映像か。LyricsDB は同じ録音を 1 つにまとめるので、別のアルバムのジャケットのことがある
    static func belongs(_ track: LyricsDBClient.Track, catalogID: String, albums: [String]) -> Bool {
        if track.appleMusicId == catalogID { return true }
        guard let album = track.album else { return false }
        return albums.contains { RecordingMatch.isSameAlbum($0, album) }
    }

    private static func playlist(of track: LyricsDBClient.Track) -> URL? {
        track.artwork?.squareHlsUrl.flatMap(URL.init(string:)).flatMap { isApple($0) ? $0 : nil }
    }

    // MARK: 映像を選ぶ

    /// ジャケットを表示する大きさ（ピクセル）。iPhone で 1000 ほど
    private static let neededPixels = 1000

    /// 大きさの足りる HEVC の中で、いちばん小さく軽いもの。どれも足りなければ、いちばん大きいもの
    static func variant(in master: String, at url: URL) -> URL? {
        let rows = master.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let variants = zip(rows, rows.dropFirst()).compactMap { info, address -> (side: Int, bandwidth: Int, url: URL)? in
            guard info.hasPrefix("#EXT-X-STREAM-INF:"), info.contains("hvc1"),
                  let side = info.firstMatch(of: /RESOLUTION=(\d+)x/).flatMap({ Int($0.1) }),
                  let bandwidth = info.firstMatch(of: /[:,]BANDWIDTH=(\d+)/).flatMap({ Int($0.1) }),
                  let link = URL(string: address, relativeTo: url)?.absoluteURL, isApple(link) else { return nil }
            return (side, bandwidth, link)
        }
        let enough = variants.filter { $0.side >= neededPixels }
        if let best = enough.min(by: { ($0.side, $0.bandwidth) < ($1.side, $1.bandwidth) }) { return best.url }
        return variants.max { ($0.side, -$0.bandwidth) < ($1.side, -$1.bandwidth) }?.url
    }

    /// 映像のファイル（区切りごとの位置が書いてあるだけで、ファイルは 1 つ）
    static func file(in variant: String, at url: URL) -> URL? {
        guard let name = variant.firstMatch(of: /#EXT-X-MAP:URI="([^"]+)"/)?.1,
              let file = URL(string: String(name), relativeTo: url)?.absoluteURL, isApple(file) else { return nil }
        return file
    }

    /// 場所は LyricsDB が教えてくるものなので、Apple のサーバーのものだけを使う
    private static func isApple(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.hasSuffix(".itunes.apple.com") == true
    }

    // MARK: 端末の容量

    private var videos: [(url: URL, size: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return files.filter { $0.pathExtension == "mp4" }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
    }

    /// 合計が `limit` バイトに収まるまで、使っていないものから消す
    func trim(to limit: Int) {
        let videos = videos.sorted { $0.used < $1.used }
        var total = videos.reduce(0) { $0 + $1.size }
        for video in videos where total > limit {
            try? FileManager.default.removeItem(at: video.url)
            total -= video.size
        }
    }

    /// 保存してある映像の合計サイズ（バイト）
    func usage() -> Int { videos.reduce(0) { $0 + $1.size } }

    func removeAll() {
        entries = [:]
        try? FileManager.default.removeItem(at: directory)
    }
}
