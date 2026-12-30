import Foundation

/// LyricsDB（https://lyricsdb.kollod.dev）の公開API（キー不要）。歌詞の第一の取得元。
///
/// - `GET /api/tracks?platform=isrc&id={ISRC}` → 登録済みの曲（曲名・アルバム・長さ・ISRC・各サービスの曲 ID）。無ければ 400
/// - `GET /api/tracks?platform=apple&id={Apple Music の曲 ID}` → 同じ形。未登録の曲は、その場で探して登録する
/// - `GET /api/tracks/{id}/lyrics?format=ttml` → 単語・音節単位の時刻付き TTML
///
/// 回数制限は IP アドレスごとに、登録済みの曲が毎分 60 回、未登録の曲が毎分 6 回。
///
/// 歌詞は AMLL・Lyricify・Apple Music・QQ Music などから集めたもので、ISRC ごとに 1 つしかない。同じ ISRC でも
/// 収録したアルバムによって歌い出しが違うことがあるので、時刻を使うかは `isTimingTrusted` で決める
enum LyricsDBClient {
    private static let base = "https://lyricsdb.kollod.dev/api"

    struct Track: Decodable, Sendable {
        let id: String
        let isrc: String?
        let appleMusicId: String?
        let title: String
        let artists: [String]
        let album: String?
        let durationMs: Double?
        let hasLyrics: Bool?

        var recording: RecordingDescription {
            RecordingDescription(title: title, artist: artists.joined(separator: ", "), album: album,
                                 length: durationMs.flatMap { $0 > 0 ? .exact($0 / 1000) : nil })
        }
    }

    /// 見つかった歌詞（`state`）と、その曲（`track`。見つからなければ nil）
    struct Found: Sendable {
        var state: LyricsStore.State
        var track: Track?
    }

    /// 再生中の録音の歌詞を探す。録音を確かめた ISRC で引き、登録が無ければ Apple Music の曲 ID で引く
    static func fetch(isrcs: [String], playing: PlayingRecording) async -> Found {
        let lookups = isrcs.prefix(2).map { ("isrc", $0) } + (playing.catalogID.map { [("apple", $0)] } ?? [])
        for (platform, id) in lookups {
            do {
                guard let data = try await request("/tracks", ["platform": platform, "id": id]),
                      let track = try? JSONDecoder().decode(Track.self, from: data),
                      track.hasLyrics != false, isPlaying(track, isrcs: Set(isrcs), playing),
                      // 翻訳と読みは、行の中に混ざった形で入っていることがあるので付けない
                      let lyrics = try await request("/tracks/\(track.id)/lyrics",
                                                     ["format": "ttml", "translation": "none", "pronunciation": "none"]),
                      let xml = String(data: lyrics, encoding: .utf8) else { continue }
                let state = state(fromTTML: xml)
                if state != .notFound { return Found(state: state, track: track) }
            } catch {
                // 回数制限（429）などのときは、問い合わせを重ねない
                return Found(state: Task.isCancelled ? .idle : .failed)
            }
        }
        return Found(state: .notFound)
    }

    /// 返ってきた曲が、再生中の録音か
    static func isPlaying(_ track: Track, isrcs: Set<String>, _ playing: PlayingRecording) -> Bool {
        guard RecordingMatch.hardMarkers(of: track.title) == playing.hardMarkers else { return false }
        if let isrc = track.isrc, isrcs.contains(isrc) { return true }
        if let id = track.appleMusicId, id == playing.catalogID { return true }
        return RecordingMatch.evidence(track.recording, playing) != nil
    }

    /// 歌詞の時刻が、再生中の録音に合わせたものか。
    /// 1. 時刻は、登録された Apple Music の曲 ID のものなので、それが再生中の曲なら使う。登録された長さは当てにならない
    ///    （「夜に駆ける」は「THE BOOK」の長さで登録されているが、曲 ID と時刻はシングルのもの。曲 ID の合う 12 曲で、
    ///    長さが 8 秒違っても、Apple Music の歌詞とのずれは 0.43 秒以内だった。2026-12-30）
    /// 2. `references`（録音を確かめた、ほかの取得元の歌詞）と比べられれば、どれかと合うこと
    /// 3. `unsure`（ISRC は合うが、別の長さで登録された歌詞）と食い違わず、登録された長さが再生中の録音と合うこと
    static func isTimingTrusted(_ lines: [LyricLine], of track: Track, _ playing: PlayingRecording,
                                references: [[LyricLine]], unsure: [[LyricLine]] = []) -> Bool {
        if let id = track.appleMusicId, id == playing.catalogID { return true }
        let verdicts = references.compactMap { LyricsTiming.agrees(lines, $0) }
        guard verdicts.isEmpty else { return verdicts.contains(true) }
        guard !unsure.contains(where: { LyricsTiming.agrees(lines, $0) == false }) else { return false }
        guard let length = playing.length, let found = track.recording.length else { return false }
        return length.gap(to: found) <= RecordingMatch.tightTolerance
    }

    /// TTML を歌詞にする。字下げの改行と空白は取り除く（単語の間の空白は、単語の中に入っている）
    static func state(fromTTML xml: String) -> LyricsStore.State {
        let compact = xml.replacing(/>\s*\n\s*</, with: "><")
        let lines = TTMLParser.parse(compact)
        if lines.contains(where: { !$0.isInterlude }) { return .synced(lines) }
        let text = LrcRedClient.untimedLines(compact)
        return text.isEmpty ? .notFound : .plain(text)
    }

    /// 登録が無ければ nil
    private static func request(_ path: String, _ query: [String: String]) async throws -> Data? {
        guard var components = URLComponents(string: base + path) else { return nil }
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 400, 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }
}
