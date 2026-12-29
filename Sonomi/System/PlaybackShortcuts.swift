import AppIntents

/// ショートカット App と Siri から選べる操作
enum ShortcutAction: String, AppEnum {
    case play, pause, togglePlayPause, next, previous, volumeUp, volumeDown

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "操作"
    static let caseDisplayRepresentations: [ShortcutAction: DisplayRepresentation] = [
        .play: .init(title: "再生", image: .init(systemName: "play.fill")),
        .pause: .init(title: "一時停止", image: .init(systemName: "pause.fill")),
        .togglePlayPause: .init(title: "再生／一時停止の切り替え", image: .init(systemName: "playpause.fill")),
        .next: .init(title: "次の曲", image: .init(systemName: "forward.fill")),
        .previous: .init(title: "前の曲", image: .init(systemName: "backward.fill")),
        .volumeUp: .init(title: "音量を上げる", image: .init(systemName: "speaker.plus.fill")),
        .volumeDown: .init(title: "音量を下げる", image: .init(systemName: "speaker.minus.fill")),
    ]

    var command: PlaybackCommand {
        switch self {
        case .play: .play
        case .pause: .pause
        case .togglePlayPause: .togglePlayPause
        case .next: .next
        case .previous: .previous
        case .volumeUp: .volumeUp
        case .volumeDown: .volumeDown
        }
    }
}

/// アプリを開かずに、Sonomi で選んでいるルームを操作する
struct ControlSonosIntent: AppIntent {
    static let title: LocalizedStringResource = "Sonosを操作"
    static let description = IntentDescription("Sonomiで選んでいるルームの再生や音量を操作します。")

    @Parameter(title: "操作", default: .togglePlayPause)
    var action: ShortcutAction

    static var parameterSummary: some ParameterSummary { Summary("Sonosで\(\.$action)") }

    init() {}
    init(_ action: ShortcutAction) { self.action = action }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = SonosStore.shared
        let earlier = store.toast
        await PlaybackCommandCenter.handler?(action.command)
        // 届かなかったのに成功したように見せない
        guard store.selectedGroup != nil, !store.isUnreachable else { throw ShortcutError(message: "Sonosスピーカーに接続できません") }
        if let failure = store.toast, failure != earlier { throw ShortcutError(message: failure) }
        return .result()
    }
}

private struct ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// 設定しなくても使える Siri の言葉と、ショートカット App に並ぶ項目
struct SonomiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ControlSonosIntent(.play),
                    phrases: ["\(.applicationName)で再生", "\(.applicationName)を再生"],
                    shortTitle: "再生", systemImageName: "play.fill")
        AppShortcut(intent: ControlSonosIntent(.pause),
                    phrases: ["\(.applicationName)で一時停止", "\(.applicationName)を止めて"],
                    shortTitle: "一時停止", systemImageName: "pause.fill")
        AppShortcut(intent: ControlSonosIntent(.next),
                    phrases: ["\(.applicationName)で次の曲", "\(.applicationName)の次の曲"],
                    shortTitle: "次の曲", systemImageName: "forward.fill")
    }
}
