import Foundation

/// LiriQo（https://github.com/AlFarrizi-Studio/LiriQo）の公開API。
///
/// Apple Music・NetEase・PetitLyrics・KuGou・QQ Music・LRCLIB などをまとめて探し、
/// 時刻を揃えた形で返す。このアプリでは Apple Music・Unison・PetitLyrics・KuGou・LRCLIB・YouTube Music の
/// 候補だけを使う（`LiriQoProvider`）。候補の選び方は `LiriQoSelection.swift`、表示する形への変換は
/// `LiriQoConversion.swift` にある
/// - `GET /v1/lyrics?title=&artist=&album=&duration=&full=1`
/// - `tracks[]`: 取得元ごとの候補。`syncLevel` は syllable / word / character / line / plain
/// - `timed[]`: 行（`start` / `end` はミリ秒）。単語単位なら `words[]`（同じくミリ秒、単語間の空白は含まない）
///
/// 既定の「quality」モードは数秒で返るが行単位の候補しか返らないことが多いので、
/// 全取得元を待つ `full=1` を使う（10秒以上かかることがある）
enum LiriQoClient {
    private static let endpoint = "https://api.liriqo-alfarrizi.my.id/v1/lyrics"

    /// LiriQo の利用規約で、2027-01-07 からすべての問い合わせに必須になる User-Agent（アプリ名とバージョン）。
    /// https://github.com/AlFarrizi-Studio/LiriQo/releases/tag/policy-2027-01-07
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Sonomi/\(version) (Sonos music player for iOS; +\(LrcRedClient.contactURL))"
    }()

    /// 同じく必須の X-Client-ID。インストールごとに 1 回だけ作って保存し、毎回同じものを送る
    /// （問い合わせごとに作り直すのは規約違反）
    static let clientID: String = {
        let key = "liriqoClientID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let id = "sonomi-ios-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    struct Response: Decodable {
        let error: String?
        let tracks: [Track]?
    }

    struct Track: Decodable {
        let provider: String
        let upstreamProvider: String?
        /// 取得元での曲名（Apple Music では「Magnetic (Sped Up)」のように版が付く）
        var title: String? = nil
        var artist: String? = nil
        var isrc: String? = nil
        var syncLevel: String?
        let duration: Double?
        var plain: String?
        var timed: [TimedLine]?
    }

    struct TimedLine: Decodable {
        let text: String
        var start: Double
        var end: Double?
        var words: [Word]?
        let agent: String?
        let isInstrumental: Bool?
        /// Apple Music のバックコーラス。本編の行とは別の行として、同じ `key`（"L9" など）で続けて返ってくる
        var isBackground: Bool? = nil
        /// 行のキー（Apple Music の itunes:key）。バックコーラスを本編の行に結び付けるのに使う
        var key: String? = nil
    }

    struct Word: Decodable {
        let text: String
        var start: Double
        var end: Double
    }

    enum Fetch {
        case found([Track])
        case notFound
        case failed
        case cancelled
    }

    /// 候補をすべて取ってくる（選ぶのは `select`）
    /// `isrc` を渡すと、LiriQo はその録音の歌詞を取る。渡さないと LiriQo が曲名などから ISRC を割り出すが、
    /// 別の版を選ぶことがある（ILLIT「Magnetic」は長さを渡しても 123 秒の Sped Up 版になった。2026-12-05）
    static func fetch(title: String, artist: String, album: String, duration: Double,
                      isrc: String? = nil) async -> Fetch {
        guard var components = URLComponents(string: endpoint) else { return .failed }
        var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "full", value: "1")]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        if let isrc, !isrc.isEmpty { items.append(URLQueryItem(name: "isrc", value: isrc)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return .failed }

        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(clientID, forHTTPHeaderField: "X-Client-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: break
            case 404: return .notFound
            default: return .failed
            }
            let body = try JSONDecoder().decode(Response.self, from: data)
            guard body.error == nil, let tracks = body.tracks, !tracks.isEmpty else { return .notFound }
            return .found(tracks)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }
}
