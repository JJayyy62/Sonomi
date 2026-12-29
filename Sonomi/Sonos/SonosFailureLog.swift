import Foundation
import os

/// Sonos への操作が失敗した理由を、端末のシステムログに残す（あとから原因を調べるため）。
/// 画面の知らせはエラー番号を出さないことがあり、すぐ消える。エラーとして書くので、アプリを閉じても残る。
///
/// 読むには、Mac の「コンソール」か `log show --predicate 'category == "SonosFailure"'` を使う
enum SonosFailureLog {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Sonomi", category: "SonosFailure")

    static func record(_ operation: String, error: Error, since start: ContinuousClock.Instant? = nil) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        let text = describe(operation, error: error, elapsed: start.map { ContinuousClock.now - $0 })
        logger.error("\(text, privacy: .public)")
    }

    /// ログの 1 行。曲やプレイリストの ID・アカウント番号・アドレスは入れない
    static func describe(_ operation: String, error: Error, elapsed: Duration?) -> String {
        let reason: String
        switch error {
        case SonosError.upnp(let code, let action): reason = "UPnP error \(code) (\(action))"
        case SonosError.http(let status): reason = "HTTP \(status)"
        case SonosError.invalidResponse: reason = "invalid response"
        case SonosError.noGroup: reason = "no speaker selected"
        default:
            let error = error as NSError
            reason = "\(error.domain) \(error.code)"
        }
        let time = elapsed.map { " after \(Int($0 / .milliseconds(1))) ms" } ?? ""
        return "\(operation) failed\(time): \(reason)"
    }
}
