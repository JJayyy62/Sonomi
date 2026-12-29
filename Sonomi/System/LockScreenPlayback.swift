import Observation
import SwiftUI
import UIKit

/// アプリの外からの操作をまとめる：ロック画面・ダイナミックアイランドの「再生中」の表示とそのボタン。
///
/// アプリは裏では動き続けない（iOS が止める）。表示を書き換えるのは、
/// - アプリが前に出ている間（曲や状態が変わるたび）
/// - ロック画面・ダイナミックアイランドのボタンが押されたとき（iOS がアプリを裏で少しだけ起こす）
///
/// 裏にいる間に曲が変わっても表示は書き換えられないので、表示が古くなる時刻（曲の終わりなど）を
/// iOS に渡しておき、その時刻を過ぎたら表示を薄くして、古い情報だと分かるようにする
@MainActor
final class LockScreenPlayback {
    static let shared = LockScreenPlayback()

    nonisolated static let liveActivityKey = "lockScreenNowPlaying"
    /// ロック画面・ダイナミックアイランドの音量ボタンを 1 回押したときの変化
    static let volumeStep = 2

    /// 一時停止（または Sonos につながらなく）なってからこの時間がたったら、表示を消す
    /// （裏にいる間は消せないので、この時刻を過ぎたら表示を薄くする）
    private static let idleTimeout: TimeInterval = 15 * 60
    /// ラジオなど長さのないものは、曲がいつ変わるか分からないので、この時間で表示を古いものとみなす
    private static let liveStaleAfter: TimeInterval = 4 * 60

    private let activity = NowPlayingActivityController()
    private let haptics = VolumeHaptics()
    private var started = false
    private var isForeground = true
    private var pausedSince: Date?
    /// ロック画面のボタンでルームを切り替えている途中（新しいルームの状態を読み終えるまで、表示を変えない）
    private var switchingRoom = false
    /// ロック画面のボタンでルームを切り替えた時刻。切り替えた先が止まっていても、しばらくは表示を残す
    /// （消すと、裏からは出し直せないので、元のルームに戻すこともできなくなる）
    private var roomSwitchedAt: Date?
    private var tickTask: Task<Void, Never>?
    private var lastVolumePress = Date.distantPast
    /// ロック画面のボタンの操作を処理している途中（裏で起こされている間も、終わるまでは Sonos とつないでおく）
    private var handlingCommand = false
    /// ジャケット画像を押して、今の曲を読み直している途中
    private var refreshing = false
    #if DEBUG
    /// 開発用：起動引数 -SonomiLiveActivityPreview <playing|paused> で、見本の曲をロック画面に出す
    /// （スピーカーの状態は見ない・変えない）
    private var previewState: NowPlayingAttributes.ContentState?
    /// 開発用：mode が stale のとき、出してから少したったら表示を古いもの（薄い表示）にする
    private var previewStale = false
    private var previewing: Bool { previewState != nil }
    #endif

    private var liveActivityEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.liveActivityKey) as? Bool ?? true
    }

    /// 起動時に一度だけ呼ぶ。ロック画面のボタンでアプリが裏で起動されたときも、ここで受け口を用意する
    func start() {
        guard !started else { return }
        started = true
        isForeground = UIApplication.shared.applicationState != .background
        #if DEBUG
        if let mode = UserDefaults.standard.string(forKey: "SonomiLiveActivityPreview") {
            // 表示を出せるのはアプリが前に出てから（scenePhaseChanged で出す）
            // mode: playing（既定）/ paused / long（長い曲名とルーム名）/ radio（長さのない曲）/ explicit（E マークの曲）
            //       / stale（出してから 10 秒で古い表示になる）
            let long = mode == "long"
            previewStale = mode == "stale"
            previewState = .init(title: long ? "夜に駆ける（THE FIRST TAKE ver.）- Acoustic Session Edition" : "ドキュメント",
                                 isExplicit: mode == "explicit" || long,
                                 artist: long ? "YOASOBI, ikura, Ayase and The First Take Session Band" : "サカナクション",
                                 roomName: long ? "リビングルームのサウンドバー" : "Sonos Beam",
                                 roomCount: 2, isPlaying: mode != "paused", position: 75,
                                 positionDate: Date(), duration: mode == "radio" ? 0 : 284, artwork: nil)
            return
        }
        #endif
        PlaybackCommandCenter.handler = { [weak self] command in await self?.perform(command) }
        activity.onArtworkReady = { [weak self] in self?.evaluate() }
        observeStore()
        tickTask = Task { [weak self] in
            // 曲の中での移動（シーク）や、一時停止してからの時間は、変化の通知では分からないので定期的に確かめる
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.evaluate()
            }
        }
        evaluate()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        let store = SonosStore.shared
        switch phase {
        case .active:
            #if DEBUG
            if let previewState {
                activity.show(previewState, staleDate: previewStale ? Date().addingTimeInterval(10) : nil,
                              canStart: true)
                return
            }
            #endif
            isForeground = true
            activity.appDidBecomeActive()
            store.enterForeground()
            evaluate()
        case .background:
            isForeground = false
            store.enterBackground()
            // 裏に回る直前の状態で表示を書き換えてから、Sonos への問い合わせをやめる。
            // 書き換えを送り終えるまで、iOS にもう少しだけ動かしてもらう
            let task = UIApplication.shared.beginBackgroundTask(withName: "LiveActivityUpdate")
            evaluate()
            Task {
                try? await Task.sleep(for: .seconds(2))
                UIApplication.shared.endBackgroundTask(task)
            }
        default:
            break
        }
    }

    /// 設定を変えたときに呼ぶ
    func settingsChanged() {
        evaluate()
    }

    // MARK: - 判断

    private func observeStore() {
        withObservationTracking {
            let store = SonosStore.shared
            _ = store.track
            _ = store.transportState
            _ = store.displayTitle
            _ = store.isExplicit
            _ = store.displayArtworkURL
            _ = store.selectedGroup?.name
            _ = store.connection
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.evaluate()
                self?.observeStore()
            }
        }
    }

    private func evaluate() {
        guard started else { return }
        #if DEBUG
        if previewing { return }
        #endif
        if switchingRoom { return }
        let store = SonosStore.shared
        let now = Date()

        // 起動してまだ Sonos とつながっていない間は、前回の表示をそのまま残す
        // （ロック画面のボタンで裏で起動されたとき、つながる前に表示を消すと、裏からは出し直せない）
        guard store.connection != .searching || store.track != nil else { return }

        let playing = store.isPlaying && store.connection == .connected
        if playing {
            pausedSince = nil
        } else if pausedSince == nil {
            pausedSince = now
        }
        let recent = playing || pausedSince.map { now.timeIntervalSince($0) < Self.idleTimeout } ?? false
        let hasMusic = store.track.map { $0.kind == .track || $0.kind == .radio } ?? false
        let justSwitched = roomSwitchedAt.map { now.timeIntervalSince($0) < Self.idleTimeout } ?? false
        let available = store.selectedGroup != nil && ((hasMusic && recent) || justSwitched)

        if available && liveActivityEnabled {
            activity.prepareArtwork(store.displayArtworkURL)
            let state = contentState(store, at: now)
            activity.show(state, staleDate: staleDate(for: state, at: now), canStart: isForeground)
        } else {
            activity.end()
        }

        // 裏では Sonos への問い合わせをやめる（このあと iOS がアプリを止める）
        if !isForeground && !handlingCommand { store.suspend() }
    }

    /// 表示が古くなる時刻。裏にいる間はこれより後の変化を表示に反映できないので、iOS はこの時刻を過ぎたら薄く表示する。
    /// - 再生中の曲：曲の終わり（次の曲に変わるはずなので）
    /// - ラジオなど長さのないもの：少したったら
    /// - 一時停止中：表示を消すはずの時刻
    private func staleDate(for state: NowPlayingAttributes.ContentState, at now: Date) -> Date {
        if state.isPlaying {
            if let interval = state.playbackInterval { return max(interval.upperBound, now.addingTimeInterval(5)) }
            return now.addingTimeInterval(Self.liveStaleAfter)
        }
        return (pausedSince ?? now).addingTimeInterval(Self.idleTimeout)
    }

    private func contentState(_ store: SonosStore, at now: Date) -> NowPlayingAttributes.ContentState {
        NowPlayingAttributes.ContentState(
            title: store.displayTitle ?? "",
            isExplicit: store.isExplicit,
            isRefreshing: refreshing ? true : nil,
            artist: store.displayArtist ?? "",
            roomName: store.selectedGroup?.name ?? "",
            roomCount: store.groups.count,
            isPlaying: store.isPlaying && store.connection == .connected,
            position: store.position(at: now),
            positionDate: now,
            duration: (store.track?.isLive ?? true) ? 0 : store.duration,
            artworkFile: activity.artworkFile,
            artwork: activity.artwork)
    }

    // MARK: - 操作

    /// ロック画面・ダイナミックアイランドのボタン
    private func perform(_ command: PlaybackCommand) async {
        let store = SonosStore.shared
        handlingCommand = true
        await store.prepareForRemoteCommand()
        // 裏で起こされたときは、まず今の曲を読み直す（寝ている間に曲が変わっていれば、表示もここで新しくなる）
        if !isForeground { await store.refreshNow() }
        switch command {
        case .refresh:
            // 「更新中」は短すぎると見えないので、少なくとも 0.8 秒は出しておく
            let started = Date()
            refreshing = true
            evaluate()
            await store.refreshNow()
            let shown = Date().timeIntervalSince(started)
            if shown < 0.8 { try? await Task.sleep(for: .seconds(0.8 - shown)) }
        case .togglePlayPause, .play, .pause:
            if command.changesPlayback(isPlaying: store.isPlaying) { await store.togglePlayPause()?.value }
            if !isForeground { await store.refreshNow() }
        case .next, .previous:
            let before = store.displayTitle
            if command == .next { await store.next()?.value } else { await store.previous()?.value }
            // 裏ではアプリがすぐ止められるので、新しい曲の情報が届くまで待ってから表示を書き換える
            if !isForeground { await waitForTrackChange(from: before) }
        case .nextRoom:
            switchingRoom = true
            await store.selectNextGroup()?.value
            switchingRoom = false
            roomSwitchedAt = Date()
            pausedSince = nil
        case .volumeDown: await changeVolume(by: -Self.volumeStep)
        case .volumeUp: await changeVolume(by: Self.volumeStep)
        }
        evaluate()
        // 曲が変わっていたら、新しいジャケット画像を縮め終えるまで待ってから表示を書き換える
        // （裏では、処理を終えるとすぐアプリが止められるので）
        if !isForeground, await activity.waitForArtwork(timeout: 3) { evaluate() }
        refreshing = false
        handlingCommand = false
        evaluate()
        // 裏では処理を終えるとすぐアプリが止められるので、書き換えを送り終えるまで待つ
        await activity.waitForPendingUpdate()
    }

    /// 曲名が変わるまで（最大 3 秒）読み直しを繰り返す。同じ曲に戻った（前の曲で頭に戻った）ときは変わらないので、時間で切る
    private func waitForTrackChange(from title: String?) async {
        let store = SonosStore.shared
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(500))
            await store.refreshNow()
            if store.displayTitle != title { return }
        }
    }

    /// 音量を今の値から変える（ロック画面のボタンと、キーボードのショートカット）
    func changeVolume(by delta: Int) async {
        let store = SonosStore.shared
        guard let group = store.selectedGroup else { return }
        // 続けて押している間は、手元の値から続けて変え、グループ内の音量の釣り合いも記録し直さない。
        // 押し始めは、今の音量をスピーカーから読み直してから変える（読めなければ変えない）
        if Date().timeIntervalSince(lastVolumePress) > 2 {
            guard await store.refreshGroupVolume() else { return }
            store.beginVolumeChange()
        }
        lastVolumePress = Date()
        if delta > 0, store.groupMuted { store.toggleMute() }
        let target = max(0, min(100, store.groupVolume + delta))
        haptics.play(atLimit: target == store.groupVolume, inForeground: isForeground)
        store.setGroupVolume(target)
        if isForeground { RotationVolumeController.shared.flashVolume(target, roomName: group.name) }
    }
}
