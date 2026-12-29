import SwiftUI

/// iPad の外付けキーボードのショートカットと、画面の上のメニューバーの項目。
///
/// 割り当ては、Mac のミュージックの一覧（https://support.apple.com/ja-jp/guide/music/mus1019/mac）に合わせる。
/// 曲送りだけは「→」ではなく「⌘→」にする。修飾キーのない矢印は、一覧の移動や文字の入力とぶつかるため
struct AppCommands: Commands {
    let store: SonosStore
    let navigator: AppNavigator

    /// 文書の中を探す標準の「検索」は使わないので外す。残すと同じ ⌘F がぶつかり、Sonomi の「検索」が出ない
    static func removeUnusedMenus() {
        let configuration = UIMainMenuSystem.Configuration()
        configuration.findingPreference = .removed
        UIMainMenuSystem.shared.setBuildConfiguration(configuration)
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("設定…", systemImage: "gearshape") { navigator.perform(.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(after: .pasteboard) {
            Button("検索", systemImage: "magnifyingglass") { navigator.perform(.search) }
                .keyboardShortcut("f")
        }
        CommandGroup(replacing: .toolbar) {
            ScreenCommands(navigator: navigator)
        }
        CommandMenu("コントロール") {
            PlaybackCommands(store: store)
        }
    }
}

/// 「表示」メニューの、再生画面・歌詞・キュー
private struct ScreenCommands: View {
    let navigator: AppNavigator

    var body: some View {
        Button(navigator.showNowPlaying ? "再生画面を閉じる" : "再生画面を開く", systemImage: "play.rectangle") {
            navigator.perform(.player)
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("歌詞", systemImage: "quote.bubble") { navigator.perform(.panel(.lyrics)) }
        Button("キュー", systemImage: "list.bullet") { navigator.perform(.panel(.queue)) }
            .keyboardShortcut("u", modifiers: [.command, .option])
    }
}

/// 「コントロール」メニュー
private struct PlaybackCommands: View {
    let store: SonosStore

    var body: some View {
        // テレビ・ライン入力には再生の操作がない（再生画面のボタンと同じ）
        let disabled = store.selectedGroup == nil || store.track?.kind == .tv || store.track?.kind == .lineIn
        Group {
            Button(store.isPlaying ? "一時停止" : "再生", systemImage: store.isPlaying ? "pause.fill" : "play.fill") {
                store.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            Button("次の曲", systemImage: "forward.fill") { store.next() }
                .keyboardShortcut(.rightArrow)
            Button("前の曲", systemImage: "backward.fill") { store.previous() }
                .keyboardShortcut(.leftArrow)
            Group {
                Button("10秒進む", systemImage: "goforward.10") { seek(forward: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("10秒戻る", systemImage: "gobackward.10") { seek(forward: false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            }
            .disabled(store.duration <= 0)
            Divider()
            Toggle("シャッフル", systemImage: "shuffle", isOn: Binding(get: { store.isShuffleOn }, set: { _ in store.toggleShuffle() }))
            Button(repeatTitle, systemImage: store.playMode.repeatMode == .one ? "repeat.1" : "repeat") { store.cycleRepeat() }
        }
        .disabled(disabled)
        Divider()
        Group {
            Button("音量を上げる", systemImage: "speaker.wave.3") { changeVolume(by: LockScreenPlayback.volumeStep) }
                .keyboardShortcut(.upArrow)
            Button("音量を下げる", systemImage: "speaker.wave.1") { changeVolume(by: -LockScreenPlayback.volumeStep) }
                .keyboardShortcut(.downArrow)
            Button(store.groupMuted ? "ミュート解除" : "ミュート", systemImage: store.groupMuted ? "speaker.wave.2" : "speaker.slash") {
                store.toggleMute()
            }
        }
        .disabled(store.selectedGroup == nil)
    }

    private var repeatTitle: String {
        switch store.playMode.repeatMode {
        case .off: "リピート: オフ"
        case .all: "リピート: すべて"
        case .one: "リピート: 1曲"
        }
    }

    private func seek(forward: Bool) {
        store.seek(to: PlayerAccessibility.seekTarget(from: store.position(), forward: forward, duration: store.duration))
    }

    private func changeVolume(by delta: Int) {
        Task { await LockScreenPlayback.shared.changeVolume(by: delta) }
    }
}
