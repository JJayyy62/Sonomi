import Foundation

/// VoiceOver で再生位置・音量・キューを操作するときの読み上げと計算
enum PlayerAccessibility {
    /// 1 回の上下スワイプで動かす量
    static let seekStep = 10.0
    static let volumeStep = 5

    /// 「3分28秒」。"3:28" のままだと時刻のように読まれることがある
    static func spokenTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        if hours > 0 { return "\(hours)時間\(minutes)分\(rest)秒" }
        return minutes > 0 ? "\(minutes)分\(rest)秒" : "\(rest)秒"
    }

    static func seekTarget(from position: Double, forward: Bool, duration: Double) -> Double {
        min(max(0, duration), max(0, position + (forward ? seekStep : -seekStep)))
    }

    static func volumeTarget(from volume: Int, up: Bool) -> Int {
        min(100, max(0, volume + (up ? volumeStep : -volumeStep)))
    }

    /// キューの曲を 1 つ上・下へ動かすときの移動先（`onMove` と同じ数え方）。端で動かせないときは nil
    static func queueMove(index: Int, up: Bool, count: Int) -> Int? {
        if up { return index > 0 ? index - 1 : nil }
        return index + 1 < count ? index + 2 : nil
    }
}
