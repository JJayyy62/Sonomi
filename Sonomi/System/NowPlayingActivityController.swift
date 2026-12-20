import ActivityKit
import Foundation
import UIKit

/// ロック画面・ダイナミックアイランドの「再生中」の表示（Live Activity）を出し、書き換え、消す
@MainActor
final class NowPlayingActivityController {
    private var activity: Activity<NowPlayingAttributes>?
    /// 最後に送った内容（同じ内容を何度も送らないように）
    private var lastState: NowPlayingAttributes.ContentState?
    /// 最後に送った「表示が古くなる時刻」
    private var lastStaleDate: Date?
    private var stateWatcher: Task<Void, Never>?
    /// 送っている途中の書き換え（順番どおりに送る）
    private var pendingUpdate: Task<Void, Never>?

    /// アートワーク：いま表示している画像の URL と、共有フォルダに置いた画像の名前、
    /// そこに置けなかったときの代わりの小さな JPEG
    private var artworkURL: URL?
    private(set) var artworkFile: String?
    private(set) var artwork: Data?
    private var artworkTask: Task<Void, Never>?
    /// 縮めたアートワークができたときに呼ぶ（表示を書き換える）
    var onArtworkReady: (() -> Void)?

    /// ロック画面で表示が横へ払われて消された。アプリをもう一度開くまでは出し直さない
    private(set) var dismissedByUser = false

    /// 設定（iPhone の 設定 > Sonomi > ライブアクティビティ）で許可されているか
    var isAuthorized: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    var isRunning: Bool { activity != nil }

    init() {
        // 前回アプリが終わったときに残った表示は、ひとつだけ引き継いで残りは消す
        let existing = Activity<NowPlayingAttributes>.activities
        if let first = existing.first(where: { $0.activityState == .active || $0.activityState == .stale }) {
            adopt(first)
        }
        for other in existing where other.id != activity?.id {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
        artworkFile = activity?.content.state.artworkFile
        artwork = activity?.content.state.artwork
    }

    /// アプリが前に出てきた（消された表示を、また出してよい）
    func appDidBecomeActive() {
        dismissedByUser = false
    }

    /// 表示を出す、または書き換える。アプリが裏にいる間は新しく出すことはできない（書き換えはできる）
    /// - Parameter staleDate: この時刻を過ぎたら、iOS が表示を古いもの（薄い表示）にする
    func show(_ state: NowPlayingAttributes.ContentState, staleDate: Date? = nil, canStart: Bool) {
        // 内容が 4KB を超えると送れないので、超えるときはアートワークを外す（曲名がとても長いときなど）
        var state = state
        if let encoded = try? JSONEncoder().encode(state), encoded.count > 3900 { state.artwork = nil }
        if let activity {
            guard needsUpdate(state) || staleDateNeedsUpdate(staleDate) else { return }
            lastState = state
            lastStaleDate = staleDate
            let previous = pendingUpdate
            pendingUpdate = Task {
                await previous?.value
                await activity.update(ActivityContent(state: state, staleDate: staleDate))
            }
            return
        }
        guard canStart, !dismissedByUser, isAuthorized else { return }
        do {
            let started = try Activity.request(attributes: NowPlayingAttributes(),
                                               content: ActivityContent(state: state, staleDate: staleDate),
                                               pushType: nil)
            adopt(started)
            lastState = state
            lastStaleDate = staleDate
        } catch {
            // 許可されていない・数が多すぎるなど。出せなければ何もしない
        }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        lastStaleDate = nil
        stateWatcher?.cancel()
        stateWatcher = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func adopt(_ activity: Activity<NowPlayingAttributes>) {
        self.activity = activity
        lastState = activity.content.state
        stateWatcher?.cancel()
        stateWatcher = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self, self.activity?.id == activity.id else { return }
                if state == .dismissed || state == .ended {
                    // 利用者が払って消した、または端末が終わらせた（8 時間たったときなど）
                    self.activity = nil
                    self.lastState = nil
                    if state == .dismissed { self.dismissedByUser = true }
                    return
                }
            }
        }
    }

    /// 古くなる時刻を送り直すか。アプリが前に出ている間は表示が正しいので、
    /// 送った時刻が近づいてきたら（ラジオを聞き続けている・一時停止したままなど）先へ延ばす
    private func staleDateNeedsUpdate(_ staleDate: Date?) -> Bool {
        guard let staleDate else { return lastStaleDate != nil }
        guard let last = lastStaleDate else { return true }
        return staleDate > last && last.timeIntervalSinceNow < 60
    }

    /// 曲・状態・アートワークが変わったか、表示上の再生位置が実際と 1.5 秒以上ずれたときだけ送る。
    /// 再生中の位置は端末が時計どおりに進めるので、毎秒送る必要はない
    private func needsUpdate(_ state: NowPlayingAttributes.ContentState) -> Bool {
        guard let last = lastState else { return true }
        var comparable = state
        comparable.position = last.position
        comparable.positionDate = last.positionDate
        if comparable != last { return true }
        let shown = last.position + (last.isPlaying ? state.positionDate.timeIntervalSince(last.positionDate) : 0)
        return abs(shown - state.position) > 1.5
    }

    // MARK: - Artwork

    /// 再生中の曲のアートワークを、ロック画面用に用意する。
    /// きれいな大きさの画像を共有フォルダに置き、あわせて表示する内容に入るごく小さな JPEG も作る
    /// （Mac のメニューバーの小さい表示では共有フォルダの画像が読めないため）
    func prepareArtwork(_ url: URL?) {
        guard url != artworkURL else { return }
        artworkURL = url
        artworkTask?.cancel()
        guard let url else {
            setArtwork(file: nil, data: nil)
            return
        }
        artworkTask = Task { [weak self] in
            let image = await ImageLoader.shared.image(for: url, pixels: Self.sharedArtworkPixels)
            guard let self, !Task.isCancelled, self.artworkURL == url else { return }
            let file = image.flatMap { Self.saveShared($0, for: url) }
            self.setArtwork(file: file,
                            data: image.flatMap { Self.thumbnail($0) })
        }
    }

    /// 送っている途中の書き換えが終わるまで待つ
    func waitForPendingUpdate() async {
        await pendingUpdate?.value
    }

    /// 縮めている途中のジャケット画像があれば、できるまで待つ（最大 timeout 秒）。待ったら true
    func waitForArtwork(timeout: TimeInterval) async -> Bool {
        guard let task = artworkTask else { return false }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(for: .seconds(timeout)) }
            await group.next()
            group.cancelAll()
        }
        return true
    }

    private func setArtwork(file: String?, data: Data?) {
        guard file != artworkFile || data != artwork else { return }
        artworkFile = file
        artwork = data
        onArtworkReady?()
    }

    /// 共有フォルダに置く画像の大きさ（ピクセル）。ダイナミックアイランドを広げたときの画像（約 64pt）の 3 倍強
    private static let sharedArtworkPixels: CGFloat = 240

    /// 共有フォルダに、きれいな JPEG で置く。名前は画像の URL から決める（同じ曲なら同じ名前）
    private static func saveShared(_ image: UIImage, for url: URL) -> String? {
        let side = sharedArtworkPixels
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let size = image.size
            let scale = max(side / max(size.width, 1), side / max(size.height, 1))
            let drawn = CGSize(width: size.width * scale, height: size.height * scale)
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
        guard let data = rendered.jpegData(compressionQuality: 0.85) else { return nil }
        let name = String(format: "%016llx.jpg", stableHash(url.absoluteString))
        return SharedArtwork.save(data, name: name)
    }

    /// 起動しても変わらない文字列のハッシュ（FNV-1a）
    private static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    /// 小さい表示用と、共有フォルダの画像が読めないときの代わり。表示する内容は全体で 4KB までなので、画像は 2.4KB 以内に収める
    /// （内容の中では Base64 になって 3 割ほど大きくなり、曲名などの文字も入るため）。
    /// できるだけ大きく・きれいなものから順に試す
    private static let artworkByteLimit = 2400

    private static func thumbnail(_ image: UIImage) -> Data? {
        for side in [84, 72, 60, 48, 40] as [CGFloat] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let rendered = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
                let size = image.size
                let scale = max(side / max(size.width, 1), side / max(size.height, 1))
                let drawn = CGSize(width: size.width * scale, height: size.height * scale)
                image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                      width: drawn.width, height: drawn.height))
            }
            for quality in [0.7, 0.55, 0.4] as [CGFloat] {
                if let data = rendered.jpegData(compressionQuality: quality), data.count <= artworkByteLimit {
                    return data
                }
            }
        }
        return nil
    }
}
