import Foundation

/// LRCLIB（https://lrclib.net）に直接問い合わせて、曲がインストゥルメンタルかを調べる。
/// 歌詞そのものは LiriQo 経由で取るので、ここでは「インストゥルメンタル」の印だけを見る。
///
/// - `GET /api/search?track_name=…&artist_name=…` → `[{trackName, artistName, duration, instrumental, plainLyrics, syncedLyrics}]`
///
/// 印は登録した人が付けるので、ときどき誤りがある。そこで、同じ録音とみなせる候補
/// （曲名・アーティスト名が合い、長さの差が `durationTolerance` 秒以内で、別の版の印が無いもの）だけを見て、
/// 印の付いた候補があり、歌詞の付いた候補が 1 つも無いときだけ「インストゥルメンタル」とする
enum LrclibClient {
    enum Verdict: Sendable, Equatable {
        /// 同じ録音の候補に印があり、歌詞の付いた候補は無い
        case instrumental
        /// 同じ録音の候補に歌詞があるか、候補が無い・印が無い（インストゥルメンタルとは言えない）
        case notInstrumental
        /// どの表記でも通信エラーで調べられなかった
        case failed
    }

    /// 同じ録音とみなす長さの差（秒）
    static let durationTolerance: Double = 3

    private struct Record: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?

        var hasLyrics: Bool {
            !(plainLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// すべての表記で探し、同じ録音の候補の印を見る。長さが分からない曲は確かめようがないので調べない
    static func verdict(names: [TrackNameVariant], duration: Double) async -> Verdict {
        guard duration > 0, let primaryTitle = names.first?.title else { return .notInstrumental }
        let perName = await withTaskGroup(of: [Record]?.self) { group in
            for name in names {
                group.addTask { await search(name) }
            }
            var all: [[Record]?] = []
            for await result in group { all.append(result) }
            return all
        }
        if perName.allSatisfy({ $0 == nil }) { return .failed }
        let matched = perName.compactMap { $0 }.joined().filter { record in
            guard let title = record.trackName, let artist = record.artistName, let length = record.duration,
                  ISRCResolver.titleMatches(title, names), ISRCResolver.artistMatches(artist, names),
                  !LyricsQuery.isDifferentVersion(title, of: primaryTitle) else { return false }
            return abs(length - duration) <= durationTolerance
        }
        if matched.contains(where: \.hasLyrics) { return .notInstrumental }
        return matched.contains { $0.instrumental == true } ? .instrumental : .notInstrumental
    }

    /// nil は通信エラー
    private static func search(_ name: TrackNameVariant) async -> [Record]? {
        guard var components = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "track_name", value: LyricsQuery.clean(name.title)),
            URLQueryItem(name: "artist_name", value: LyricsQuery.primaryArtist(name.artist)),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Sonomi/1.0 (Sonos music player for iOS; +\(LrcRedClient.contactURL))",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await ResponseMemo.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }
}
