import Foundation

/// LyricsDB（https://lyricsdb.kollod.dev）の公開API（キー不要）。歌詞の第一の取得元。
///
/// - `GET /api/tracks?platform=isrc&id={ISRC}` → 登録済みの曲（曲名・アルバム・長さ・ISRC・各サービスの曲 ID）。無ければ 400
/// - `GET /api/tracks?platform=apple&id={Apple Music の曲 ID}` → 同じ形。未登録の曲は、その場で探して登録する
/// - `GET /api/tracks/{id}/lyrics?format=ttml` → 単語・音節単位の時刻付き TTML。`translation={言語}` を付けると、各行に訳が付く
/// - `GET /api/tracks/{id}/layers` → 付いている翻訳と読みの一覧（言語・提供元・人が訳したものか）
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
        /// 歌詞の言語（"en" など）と、翻訳があるか
        var lyricsLanguage: String?
        var hasTranslation: Bool?
        var artwork: Artwork?

        /// Apple Music の動くジャケット（正方形。HLS）。無い曲では nil
        struct Artwork: Decodable, Sendable {
            var squareHlsUrl: String?
        }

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
    /// 人が訳した `language` の訳があれば、歌詞に付ける（表示するかは `ProvidedTranslation`）
    static func fetch(isrcs: [String], playing: PlayingRecording,
                      language: String = TranslationSettings.targetLanguage) async -> Found {
        let lookups = isrcs.prefix(2).map { ("isrc", $0) } + (playing.catalogID.map { [("apple", $0)] } ?? [])
        for (platform, id) in lookups {
            do {
                guard let track = try await track(platform: platform, id: id),
                      isPlaying(track, isrcs: Set(isrcs), playing) else { continue }
                await MotionArtwork.shared.remember(track, catalogID: playing.catalogID, albums: playing.albums)
                guard track.hasLyrics != false else { continue }
                // どの訳が付いてくるかは歌詞だけでは分からないので、同時に一覧も見る
                let mayBeTranslated = track.hasTranslation != false
                    && track.lyricsLanguage.map { LyricsLanguage.isSameLanguage($0, language) } != true
                async let layers = mayBeTranslated ? layers(of: track.id) : []
                guard let lyrics = try await request("/tracks/\(track.id)/lyrics", [
                    "format": "ttml", "translation": mayBeTranslated ? language : "none", "pronunciation": "none",
                ]), var xml = String(data: lyrics, encoding: .utf8) else { continue }
                if !hasProvidedTranslation(await layers, in: language) { xml = withoutTranslations(xml) }
                let state = state(fromTTML: xml)
                if state != .notFound { return Found(state: state, track: track) }
            } catch {
                // 回数制限（429）などのときは、問い合わせを重ねない
                return Found(state: Task.isCancelled ? .idle : .failed)
            }
        }
        return Found(state: .notFound)
    }

    /// 歌詞に付いている翻訳や読み（`/tracks/{id}/layers`）
    struct Layer: Decodable, Sendable {
        var kind: String?
        var lang: String?
        var source: String?
        var authorship: String?
        /// 歌詞に付けて返ってくるのは、同じ言語のうちこれが true のもの
        var preferred: Bool?
    }

    /// Apple Music の、人が訳したものがあり、それが歌詞に付いてくるか。
    /// 機械訳や、有志の訳・出どころの分からない訳は使わず、Gemini に任せる
    static func hasProvidedTranslation(_ layers: [Layer], in language: String) -> Bool {
        layers.contains {
            $0.kind == "translation" && $0.source == "apple-music" && $0.authorship == "human" && $0.preferred == true
                && $0.lang.map { LyricsLanguage.isSameLanguage($0, language) } == true
        }
    }

    /// 付いている翻訳と読みの一覧。分からなければ空
    private static func layers(of id: String) async -> [Layer] {
        struct Response: Decodable { let layers: [Layer] }
        guard let data = try? await request("/tracks/\(id)/layers", [:]) else { return [] }
        return (try? JSONDecoder().decode(Response.self, from: data))?.layers ?? []
    }

    /// 使わない訳を取り除く
    static func withoutTranslations(_ xml: String) -> String {
        xml.replacing(/<span\b[^>]*ttm:role="x-translation"[^>]*>[^<]*<\/span>/, with: "")
    }

    /// 登録されている曲。無ければ nil
    static func track(platform: String, id: String) async throws -> Track? {
        guard let data = try await request("/tracks", ["platform": platform, "id": id]) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: data)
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
        let lines = TTMLParser.parse(compact, keepingShortEvenSplits: true)
        if lines.contains(where: { !$0.isInterlude }) { return .synced(lines) }
        let text = LrcRedClient.untimedLines(compact)
        return text.isEmpty ? .notFound : .plain(text)
    }

    /// 登録が無ければ nil
    private static func request(_ path: String, _ query: [String: String]) async throws -> Data? {
        guard var components = URLComponents(string: base + path) else { return nil }
        components.queryItems = HTTP.queryItems(query)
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
