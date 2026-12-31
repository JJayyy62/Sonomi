import AVFoundation
import SwiftUI

/// 再生画面のジャケットの上に、Apple Music の動くジャケットを重ねる。映像が無い曲では何も出さない。
///
/// 設定がオフのとき、「視差効果を減らす」や低電力モードのときは、取りにも行かず、静止画のままにする。
/// 一時停止中は、映像もそこで止める
struct MotionArtworkView: View {
    let cornerRadius: CGFloat

    @Environment(SonosStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MotionArtwork.enabledKey) private var isEnabled = true
    @State private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var video: (file: URL, cover: Cover)?

    /// 同じアルバムの曲が続くときに、映像を出したままにするための、ジャケットの区別
    private struct Cover: Equatable {
        var album: String
        var artist: String
    }

    private struct LoadKey: Equatable {
        var query: SongQuery?
        var isAllowed: Bool
    }

    /// 曲を続けて飛ばしている間は、映像を取りに行かない。歌詞を探すときに映像も見つかるので、それも待つ
    private static let delay: Duration = .seconds(3)

    private var query: SongQuery? {
        #if DEBUG
        if let request = LyricsPreviewRequest.fromLaunchArguments, LyricsPreviewRequest.usesPlayer { return request.query }
        #endif
        guard store.pendingTrack == nil, let track = store.track, track.kind == .track, !track.title.isEmpty else { return nil }
        return track.songQuery
    }

    private var isPlaying: Bool {
        #if DEBUG
        if LyricsPreviewRequest.fromLaunchArguments != nil, LyricsPreviewRequest.usesPlayer { return true }
        #endif
        return store.isPlaying
    }

    private var isAllowed: Bool { isEnabled && !reduceMotion && !isLowPower }

    private static func cover(of query: SongQuery) -> Cover {
        // アルバム名が分からなければ、曲ごとに区別する
        Cover(album: query.album?.nilIfEmpty ?? query.title, artist: query.artist)
    }

    var body: some View {
        ZStack {
            if isAllowed, let video, let query, video.cover == Self.cover(of: query) {
                LoopingVideo(file: video.file, isPlaying: isPlaying && scenePhase == .active)
                    .id(video.file)
                    .transition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeOut(duration: 0.25), value: query.map(Self.cover))
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)) { _ in
                isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        .task(id: LoadKey(query: query, isAllowed: isAllowed)) {
            guard isAllowed, let query else { return }
            var file = await MotionArtwork.shared.video(for: query, cachedOnly: true)
            if file == nil {
                try? await Task.sleep(for: Self.delay)
                guard !Task.isCancelled else { return }
                file = await MotionArtwork.shared.video(for: query)
            }
            guard !Task.isCancelled else { return }
            video = file.map { ($0, Self.cover(of: query)) }
        }
    }
}

/// 音の無い映像を、切れ目なく繰り返す
private struct LoopingVideo: UIViewRepresentable {
    let file: URL
    let isPlaying: Bool

    func makeUIView(context: Context) -> PlayerView { PlayerView(file: file) }

    func updateUIView(_ view: PlayerView, context: Context) {
        if isPlaying { view.player.play() } else { view.player.pause() }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) { view.stop() }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var readiness: NSKeyValueObservation?

        init(file: URL) {
            super.init(frame: .zero)
            // 端末で流しているほかのアプリの音を止めない
            try? AVAudioSession.sharedInstance().setCategory(.ambient)
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
            guard let layer = layer as? AVPlayerLayer else { return }
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            // 最初のコマが出せるまでは、下のジャケットを見せておく
            alpha = 0
            readiness = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                Task { @MainActor in UIView.animate(withDuration: 0.4) { self?.alpha = 1 } }
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func stop() {
            readiness = nil
            looper?.disableLooping()
            looper = nil
            player.pause()
            player.removeAllItems()
        }
    }
}
