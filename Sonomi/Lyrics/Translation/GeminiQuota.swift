import Foundation
import os

/// Gemini の利用回数の上限（429）を覚えておき、上限に達したモデルには回復するまで頼まない。
///
/// 無料枠は「1 日 20 回」のようにモデルごとに決まっていて、使い切ったモデルに頼んでも 429 が返るだけになる。
/// 覚えておかないと、曲ごとに使い切ったモデルへ順に頼んでは断られることを繰り返す
/// （1 分あたりの上限には、その間だけ頼まない）。アプリを閉じても忘れないよう、端末に保存する
final class GeminiQuota: Sendable {
    static let shared = GeminiQuota(defaults: .standard)

    private struct Book: Codable {
        /// モデル名 → この時刻まで頼まない
        var blockedUntil: [String: Date] = [:]
        /// 別名 → 実際のモデル名（"gemini-flash-latest" → "gemini-3.8-flash"）。上限は実際のモデルに付く
        var aliases: [String: String] = [:]
    }

    private let state: OSAllocatedUnfairLock<Book>
    /// UserDefaults はどのスレッドから使っても安全
    nonisolated(unsafe) private let defaults: UserDefaults
    private static let storageKey = "gemini.quota"

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Book.self, from: $0) }
        state = OSAllocatedUnfairLock(initialState: saved ?? Book())
    }

    /// 上限に達していて、まだ回復していなければ、その時刻
    func blockedUntil(_ model: String, now: Date = Date()) -> Date? {
        state.withLock { book in
            [model, book.aliases[model]].compactMap { $0 }
                .compactMap { book.blockedUntil[$0] }.filter { $0 > now }.max()
        }
    }

    /// 別名で頼んで、実際に答えたモデルの名前
    func learn(alias: String, model: String) {
        guard alias != model else { return }
        update { $0.aliases[alias] = model }
    }

    /// 429 の返事から、いつまで頼まないかを決めて覚える。1 日の上限なら true
    @discardableResult
    func record(_ message: String, for model: String, now: Date = Date()) -> Limit {
        let limit = Self.limit(in: message, now: now)
        let real = Self.quotaModel(in: message)
        update { book in
            for name in Set([model, real, book.aliases[model]].compactMap { $0 }) {
                book.blockedUntil[name] = max(book.blockedUntil[name] ?? .distantPast, limit.until)
            }
            if let real { book.aliases[model] = model == real ? nil : real }
        }
        return limit
    }

    private func update(_ change: (inout Book) -> Void) {
        let book = state.withLock { book in
            change(&book)
            book.blockedUntil = book.blockedUntil.filter { $0.value > Date() }
            return book
        }
        defaults.set(try? JSONEncoder().encode(book), forKey: Self.storageKey)
    }

    // MARK: 返事を読む

    struct Limit: Equatable {
        var until: Date
        /// 1 日の上限か（違えば 1 分あたりなどの、すぐ回復する上限）
        var isDaily: Bool
    }

    /// 返事には、上限の種類（quotaId）と、あとどれだけで回復するか（"Please retry in 16h19m10.7s" や retryDelay "37s"）が入っている
    static func limit(in message: String, now: Date) -> Limit {
        let isDaily = message.contains("PerDay")
        if let wait = retryDelay(in: message) {
            return Limit(until: now.addingTimeInterval(wait + 1), isDaily: isDaily)
        }
        return Limit(until: isDaily ? nextReset(after: now) : now.addingTimeInterval(60), isDaily: isDaily)
    }

    private static func retryDelay(in message: String) -> TimeInterval? {
        if let match = message.firstMatch(of: /retry in ((?:\d+h)?(?:\d+m)?(?:[\d.]+s)?)/), !match.1.isEmpty {
            var total: TimeInterval = 0
            for part in match.1.matches(of: /([\d.]+)([hms])/) {
                let value = Double(part.1) ?? 0
                total += value * (part.2 == "h" ? 3600 : part.2 == "m" ? 60 : 1)
            }
            return total
        }
        if let match = message.firstMatch(of: /"retryDelay"\s*:\s*"([\d.]+)s"/) { return Double(match.1) }
        return nil
    }

    /// 上限の付いた、実際のモデルの名前（quotaDimensions の model）
    private static func quotaModel(in message: String) -> String? {
        message.firstMatch(of: /"model"\s*:\s*"([^"]+)"/).map { String($0.1) }
    }

    /// 1 日の上限が回復する時刻（太平洋時間の 0 時。日本時間では 16 時か 17 時）
    static func nextReset(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0),
                                 matchingPolicy: .nextTime) ?? now.addingTimeInterval(24 * 3600)
    }
}
