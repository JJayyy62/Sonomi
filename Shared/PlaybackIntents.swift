import AppIntents
import Foundation

/// ロック画面・ダイナミックアイランド・コントロールセンターのボタンと、ショートカットから送る操作
enum PlaybackCommand: Sendable {
    case togglePlayPause, next, previous
    /// 今の状態にかかわらず再生する・止める（ショートカット用）
    case play, pause
    /// 操作するルーム（グループ）を次のルームに切り替える
    case nextRoom
    /// 音量を 1 段下げる・上げる
    case volumeDown, volumeUp
    /// 今の曲を Sonos から読み直して、表示を新しくする（アプリが裏で止まっている間に曲が変わったとき用）
    case refresh

    /// 再生と停止を切り替える必要があるか。もうその状態なら何もしない
    func changesPlayback(isPlaying: Bool) -> Bool {
        switch self {
        case .togglePlayPause: true
        case .play: !isPlaying
        case .pause: isPlaying
        default: false
        }
    }
}

/// ボタンの操作を受け取る先。
/// `LiveActivityIntent` はアプリの中で実行される（アプリが止まっていれば裏で起動される）ので、
/// アプリが起動時にここへ処理を入れる。ウィジェット拡張の中では使われない
@MainActor
enum PlaybackCommandCenter {
    static var handler: (@MainActor (PlaybackCommand) async -> Void)?
}

/// 表示を新しくする（ジャケット画像を押したとき）。
/// `Toggle` から送ると、押した瞬間に端末がジャケット画像を「更新中」の絵に切り替えてくれる
struct RefreshNowPlayingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "表示を新しくする"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.refresh)
        return .result()
    }
}

/// 再生／一時停止。`Toggle` から送ると、押した瞬間に端末がボタンの絵を切り替えてくれる
/// （アプリに届くまでの数秒、押したのに変わらないように見えるのを防ぐ）
struct TogglePlaybackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "再生／一時停止"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.togglePlayPause)
        return .result()
    }
}

struct NextTrackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "次の曲"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.next)
        return .result()
    }
}

struct NextRoomIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "次のルーム"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.nextRoom)
        return .result()
    }
}

struct VolumeDownIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "音量を下げる"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.volumeDown)
        return .result()
    }
}

struct VolumeUpIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "音量を上げる"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.volumeUp)
        return .result()
    }
}

struct PreviousTrackIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "前の曲"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await PlaybackCommandCenter.handler?(.previous)
        return .result()
    }
}
