import Foundation
import MusicKit

/// Apple Music API への問い合わせ。開発者トークンとユーザートークンは MusicKit が付ける。
///
/// MusicKit は、中身の無い 401 を、エラーにせず成功のように返すことがある（2027-01-01 に確認。MusicKit を有効にした直後、
/// Apple の一部のサーバーだけが返していた）。「見つからない」と取り違えないよう、状態コードを必ず確かめ、少し待って試し直す
struct AppleMusicAPI: Sendable {
    enum Failure: LocalizedError {
        /// Apple Music へのアクセスを許可していない
        case notAuthorized
        /// トークンを取れなかった（MusicKit を有効にしていない、サインインしていないなど）
        case token(MusicTokenRequestError)
        /// その ID のものが無い
        case notFound
        case status(Int)

        var errorDescription: String? {
            switch self {
            case .notAuthorized: "Apple Musicへのアクセスが許可されていません。設定 > 音楽サービス > Apple Music で許可してください。"
            case .token: "Apple Musicに接続できませんでした。設定 > 音楽サービス > Apple Music で理由を確認できます。"
            case .notFound: "Apple Musicで見つかりませんでした。"
            case .status: nil
            }
        }
    }

    /// 返事の中身と状態コード
    typealias Load = @Sendable (URLRequest) async throws -> (data: Data, status: Int)

    static let shared = AppleMusicAPI()

    private let load: Load
    private let retryDelays: [Duration]

    init(retryDelays: [Duration] = [.milliseconds(300), .milliseconds(800), .milliseconds(1500)],
         load: @escaping Load = AppleMusicAPI.musicKit) {
        self.retryDelays = retryDelays
        self.load = load
    }

    func data(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        try await send(URLRequest(url: Self.url(path, query))) { $0 == 401 || $0 == 429 || $0 >= 500 }
    }

    /// 追加や作成。サーバー側の失敗（5xx）は、受け付けられたあとかもしれず、試し直すと同じ曲が 2 回入りうるので、
    /// 受け付けられていないと分かるときだけ試し直す
    func post(_ path: String, _ query: [String: String] = [:], body: (some Encodable)? = Data?.none) async throws {
        var request = URLRequest(url: Self.url(path, query))
        request.httpMethod = "POST"
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        _ = try await send(request) { $0 == 401 || $0 == 429 }
    }

    private func send(_ original: URLRequest, retryIf canRetry: (Int) -> Bool) async throws -> Data {
        var request = original
        for delay in retryDelays.map(Optional.some) + [nil] {
            let (data, status) = try await load(request)
            switch status {
            case 200..<300: return data
            case 404: throw Failure.notFound
            case _ where canRetry(status): break
            default: throw Failure.status(status)
            }
            guard let delay else { throw Failure.status(status) }
            try await Task.sleep(for: delay)
            // 失敗した返事が残っていても、それを使わない
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        throw Failure.status(0)
    }

    func get<Value: Decodable>(_ type: Value.Type, _ path: String, _ query: [String: String] = [:]) async throws -> Value {
        try JSONDecoder().decode(type, from: await data(path, query))
    }

    static func url(_ path: String, _ query: [String: String]) -> URL {
        var components = URLComponents(string: "https://api.music.apple.com/v1/\(path)")!
        if !query.isEmpty { components.queryItems = HTTP.queryItems(query) }
        // 「+」はそのままだと空白とみなされる
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    @Sendable private static func musicKit(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        guard MusicAuthorization.currentStatus == .authorized else { throw Failure.notAuthorized }
        do {
            let response = try await MusicDataRequest(urlRequest: request).response()
            return (response.data, response.urlResponse.statusCode)
        } catch let error as MusicDataRequest.Error {
            return (error.originalResponse.data, error.status)
        } catch let error as MusicTokenRequestError {
            throw Failure.token(error)
        }
    }
}
