import Foundation

/// 通信の共通の部分。待つ長さ（timeout）やヘッダーは取得元ごとに違うので、問い合わせる側が `URLRequest` に入れる
enum HTTP {
    /// 公開 API に名乗る User-Agent（連絡先のメールなど、別の決まりがある取得元はそれぞれで決める）
    static let userAgent = "Sonomi/1.0 (Sonos music player for iOS; +\(LrcRedClient.contactURL))"
    /// ブラウザー向けのページを読むときの User-Agent
    static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)"

    /// 200 で返ってきた中身。通信エラーや、ほかの状態コードなら nil
    /// - Parameter memoized: 1 回の歌詞探しの中で、同じ URL の結果を使い回す（`ResponseMemo`）
    static func data(for request: URLRequest, memoized: Bool = false) async -> Data? {
        guard let (data, response) = try? await (memoized ? ResponseMemo.data(for: request)
                                                          : URLSession.shared.data(for: request)),
              response.httpStatus == 200 else { return nil }
        return data
    }

    static func data(from url: URL) async -> Data? {
        await data(for: URLRequest(url: url))
    }

    /// Web ページの HTML
    static func page(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        return await data(for: request).map { String(decoding: $0, as: UTF8.self) }
    }
}

extension URLResponse {
    /// HTTP の状態コード（HTTP の応答でなければ 0）
    var httpStatus: Int { (self as? HTTPURLResponse)?.statusCode ?? 0 }
}
