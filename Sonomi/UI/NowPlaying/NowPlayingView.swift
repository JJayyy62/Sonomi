import SwiftUI

struct NowPlayingView: View {
    enum Panel { case none, lyrics, queue }

    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// 歌詞・キューのどちらを開いているか。最小化して開き直したときに同じ画面を出すため、外（RootView）で持つ
    @Binding var panel: Panel
    @State private var palette = ArtworkPalette.fallback
    @State private var showRooms = false
    @State private var showQuality = false
    @State private var showSound = false
    @State private var showSaveQueue = false
    @Namespace private var artworkSpace
    /// 歌詞の表示中にしばらく触らないと、再生ボタンなどを隠して歌詞を広く見せる（Apple Music と同じ）
    @State private var controlsHidden = false
    @State private var hideTask: Task<Void, Never>?
    /// 画面に指が触れている間（その間は隠さない）
    @State private var touching = false

    /// 最後に触ってから操作部分を隠すまでの時間（秒）。Apple Music の画面録画（2026-12-05）では 4〜5 秒ほど
    private static let hideDelay: Double = 4

    /// 歌詞・キューの欄の位置（ここで始めたドラッグは欄のスクロールに使い、閉じる操作にはしない）
    @State private var panelFrame = PanelFrame()
    /// 左右のスワイプで曲を切り替える操作（ジャケットと曲名の上で始めたときだけ）
    @State private var skipSwipe = SkipSwipe()
    @State private var skipCount = 0

    var body: some View {
        // 下へスワイプすると、画面が指について下がり、離すとミニプレーヤーへ戻る（Apple Music と同じ）
        PullDownToClose(canStart: { [panel, panelFrame] start in
            panel == .none || !panelFrame.rect.contains(start)
        }, close: { dismiss() }, skipSwipe: skipSwipe, canSkip: canSkip, skip: skip) {
            content
        }
        .sensoryFeedback(.impact(weight: .light), trigger: skipCount)
        // どこを触っても（歌詞を動かす・行をタップするのも含めて）操作部分を出し、隠すまでの時間を数え直す
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !touching else { return }
                    touching = true
                    userInteracted()
                }
                .onEnded { _ in
                    touching = false
                    userInteracted()
                }
        )
        .onAppear { scheduleHide() }
        .onChange(of: panel) { _, _ in userInteracted() }
        .onChange(of: store.isPlaying) { _, _ in userInteracted() }
        .onChange(of: store.lyrics.state.isSynced) { _, _ in userInteracted() }
        // シートを閉じたら、そこから数え直す
        .onChange(of: showRooms || showSound || showQuality || showSaveQueue) { _, _ in userInteracted() }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .sonosToast()
        // 曲を飛ばしたときは、先に出したジャケットに背景の色も合わせる
        .task(id: store.pendingTrack?.artworkURL ?? store.track?.artworkURL) {
            let next = await ArtworkPalette.load(from: store.pendingTrack?.artworkURL ?? store.track?.artworkURL)
            withAnimation(.easeInOut(duration: 1)) { palette = next }
        }
        .sheet(isPresented: $showRooms) {
            RoomPickerView()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSound) {
            NavigationStack {
                SoundRoomsView(speakers: store.selectedGroup?.members ?? [])
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完了") { showSound = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .saveQueuePrompt(isPresented: $showSaveQueue)
        .sheet(isPresented: $showQuality) {
            QualityInfoSheet(quality: store.quality, deviceName: store.selectedGroup?.name ?? "")
                .presentationDetents([.medium])
        }
    }

    private var content: some View {
        ZStack {
            AnimatedMeshBackground(palette: palette, animate: store.isPlaying, dimmedForLyrics: panel == .lyrics)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                grabber

                Group {
                    switch panel {
                    case .none:
                        largeArtwork
                    case .lyrics:
                        VStack(spacing: 0) {
                            compactHeader
                            LyricsPanel().modifier(PanelFrameReader(frame: panelFrame))
                        }
                    case .queue:
                        VStack(spacing: 0) {
                            compactHeader
                            QueuePanel().modifier(PanelFrameReader(frame: panelFrame))
                        }
                    }
                }
                .frame(maxHeight: .infinity)

                if !controlsHidden {
                    // Apple Music と同じく、少し下へずれながら消える（歌詞の欄はその分だけ下へ広がる）
                    PlayerControls(panel: $panel, showRooms: $showRooms, showQuality: $showQuality, showSound: $showSound, showSaveQueue: $showSaveQueue,
                                   skipSwipe: skipSwipe)
                        .transition(.offset(y: 40).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 6)
        }
        .coordinateSpace(.named(PullDownToClose<EmptyView>.space))
        // 1 画面に全部の操作が収まるよう、これより大きい文字は止める
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // VoiceOver の「戻る」（2 本指で Z）
        .accessibilityAction(.escape) { dismiss() }
    }

    /// 曲送りができる音源か（テレビ・ライン入力には前後の曲がない）
    private var canSkip: Bool {
        guard let kind = store.track?.kind else { return false }
        return kind != .tv && kind != .lineIn
    }

    /// 左にスワイプで次の曲、右にスワイプで前の曲（ミニプレーヤーと同じ）
    private func skip(_ direction: SkipSwipe.Direction) {
        switch direction {
        case .next: store.next()
        case .previous: store.previousTrack()
        }
        skipCount += 1
    }

    /// 操作部分を隠してよいとき：時間同期の歌詞を表示して再生している間（一時停止中は隠さない）
    private var canHideControls: Bool {
        panel == .lyrics && store.isPlaying && store.lyrics.state.isSynced
            // 読み上げやスイッチで操作している間は、画面に触れなくても操作部分が要る
            && !UIAccessibility.isVoiceOverRunning && !UIAccessibility.isSwitchControlRunning
    }

    /// 触ったら操作部分を出し、隠すまでの時間を数え直す
    private func userInteracted() {
        if controlsHidden {
            withAnimation(.easeOut(duration: 0.3)) { controlsHidden = false }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard canHideControls else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(Self.hideDelay))
            guard !Task.isCancelled, canHideControls, !touching,
                  !showRooms, !showSound, !showQuality, !showSaveQueue else { return }
            withAnimation(.easeInOut(duration: 0.3)) { controlsHidden = true }
        }
    }

    private var grabber: some View {
        Button { dismiss() } label: {
            Capsule()
                .fill(.white.opacity(0.4))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("閉じる")
    }

    /// 大きなアートワーク。一時停止すると少し縮む
    private var largeArtwork: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ArtworkView(url: store.displayArtworkURL, cornerRadius: 12, placeholderSymbol: placeholderSymbol,
                        seed: store.track?.title)
                .matchedGeometryEffect(id: "artwork", in: artworkSpace)
                .frame(width: side, height: side)
                .scaleEffect(store.isPlaying ? 1 : 0.8)
                .shadow(color: .black.opacity(store.isPlaying ? 0.45 : 0.25), radius: store.isPlaying ? 28 : 12,
                        y: store.isPlaying ? 16 : 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.spring(response: 0.5, dampingFraction: 0.68), value: store.isPlaying)
                // 曲名はすぐ下で読み上げる
                .accessibilityHidden(true)
        }
        .padding(.vertical, 18)
        .modifier(SkipSwipeArea(swipe: skipSwipe, id: "artwork"))
    }

    private var compactHeader: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
            ArtworkView(url: store.displayArtworkURL, cornerRadius: 6, placeholderSymbol: placeholderSymbol,
                        seed: store.track?.title)
                .matchedGeometryEffect(id: "artwork", in: artworkSpace)
                .frame(width: 60, height: 60)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                .onTapGesture { setPanel(.none) }
                .accessibilityElement()
                .accessibilityLabel("アートワーク")
                .accessibilityHint("歌詞やキューを閉じます")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { setPanel(.none) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    MarqueeText(store.displayTitle ?? "再生停止中", leadingBleed: 10,
                                trailingBleed: store.isExplicit ? 0 : 8)
                        .font(.headline)
                    if store.isExplicit { ExplicitBadge(font: .footnote, color: Theme.playerSecondary) }
                }
                MarqueeText(store.displayArtist ?? "", leadingBleed: 10, trailingBleed: 8)
                    .font(.subheadline)
                    .foregroundStyle(Theme.playerSecondary)
                    .modifier(SongPageMenu(name: store.displayArtist ?? ""))
            }
            // 曲名とアーティスト名は、そろって流れ始める
            .marqueeGroup()
            }
            .modifier(SkipSwipeArea(swipe: skipSwipe, id: "header"))
            // 右の Spacer と幅を分け合わず、ボタンの手前まで文字を見せる
            .layoutPriority(1)
            Spacer(minLength: 8)
            PlayerMoreMenu(panel: $panel, openSound: { showSound = true }, saveQueue: { showSaveQueue = true })
        }
        .padding(.vertical, 14)
    }

    private var placeholderSymbol: String {
        switch store.track?.kind {
        case .tv: return "tv"
        case .radio: return "dot.radiowaves.left.and.right"
        case .lineIn: return "cable.connector"
        default: return "music.note"
        }
    }

    private func setPanel(_ next: Panel) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { panel = next }
    }
}

// MARK: - Controls

struct PlayerControls: View {
    @Environment(SonosStore.self) private var store
    @Binding var panel: NowPlayingView.Panel
    @Binding var showRooms: Bool
    @Binding var showQuality: Bool
    @Binding var showSound: Bool
    @Binding var showSaveQueue: Bool
    let skipSwipe: SkipSwipe

    var body: some View {
        VStack(spacing: 0) {
            if panel == .none {
                titleRow
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
            ProgressScrubber(showQuality: $showQuality)
            transport
                .padding(.vertical, 14)
            VolumeBar()
            bottomBar
                .padding(.top, 14)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // 左は画面の端（余白 26pt）までぼかしをはみ出させる
                    MarqueeText(store.displayTitle ?? "再生停止中", leadingBleed: 26,
                                trailingBleed: store.isExplicit ? 0 : 8)
                        .font(.title3.weight(.bold))
                    if store.isExplicit { ExplicitBadge(font: .subheadline, color: Theme.playerSecondary) }
                }
                MarqueeText(subtitle, leadingBleed: 26, trailingBleed: 8)
                    .font(.title3)
                    .foregroundStyle(Theme.playerSecondary)
                    .modifier(SongPageMenu(name: subtitle))
                // 音楽の取得元（Apple Music など）は歌手名の下の段に出す
                if let source = store.currentSource {
                    ServiceTag(source: source, textColor: Theme.playerSecondary)
                        .padding(.top, 4)
                }
            }
            // 曲名とアーティスト名は、そろって流れ始める
            .marqueeGroup()
            .modifier(SkipSwipeArea(swipe: skipSwipe, id: "title"))
            .layoutPriority(1)
            Spacer(minLength: 8)
            PlayerMoreMenu(panel: $panel, openSound: { showSound = true }, saveQueue: { showSaveQueue = true })
        }
    }

    private var subtitle: String {
        guard let track = store.track else { return store.selectedGroup?.name ?? "" }
        if track.kind == .tv { return store.selectedGroup?.name ?? "" }
        let artist = store.displayArtist ?? track.artist
        return artist.isEmpty ? (track.stationName ?? "") : artist
    }

    private var transport: some View {
        HStack {
            Spacer()
            Button { store.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 32))
            }
            .accessibilityLabel("前の曲")
            Spacer()
            Button { store.togglePlayPause() } label: {
                Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 46))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(TransportButtonStyle(size: 88))
            .accessibilityLabel(store.isPlaying ? "一時停止" : "再生")
            Spacer()
            Button { store.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 32))
            }
            .accessibilityLabel("次の曲")
            Spacer()
        }
        .buttonStyle(TransportButtonStyle())
        .foregroundStyle(.white)
        .disabled(store.track?.kind == .tv || store.track?.kind == .lineIn)
        .sensoryFeedback(.impact(weight: .light), trigger: store.isPlaying)
    }

    private var bottomBar: some View {
        HStack {
            PanelToggleButton(title: "歌詞", symbol: panel == .lyrics ? "quote.bubble.fill" : "quote.bubble", isOn: panel == .lyrics) {
                toggle(.lyrics)
            }
            Spacer()
            Button { showRooms = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: (store.selectedGroup?.members.count ?? 1) > 1 ? "hifispeaker.2.fill" : "hifispeaker.fill")
                    Text(store.selectedGroup?.name ?? "スピーカー")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.playerSecondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("スピーカー: \(store.selectedGroup?.name ?? "未接続")")
            .accessibilityHint("スピーカーとグループを選びます")
            Spacer()
            PanelToggleButton(title: "キュー", symbol: "list.bullet", isOn: panel == .queue, badgeSymbols: queueBadgeSymbols) {
                toggle(.queue)
            }
        }
    }

    /// Apple Music と同じく、シャッフル・リピート中はキューのボタンに記号を重ねる
    private var queueBadgeSymbols: [String] {
        var symbols: [String] = []
        if store.isShuffleOn { symbols.append("shuffle") }
        switch store.playMode.repeatMode {
        case .off: break
        case .all: symbols.append("repeat")
        case .one: symbols.append("repeat.1")
        }
        return symbols
    }

    private func toggle(_ target: NowPlayingView.Panel) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            panel = panel == target ? .none : target
        }
    }
}

/// アーティスト名を押すと、曲のアルバム・アーティストのページを選べるようにする（Apple Music と同じ）
private struct SongPageMenu: ViewModifier {
    @Environment(SonosStore.self) private var store
    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    /// 読み上げ用の、表示している名前
    let name: String

    /// ページを開ける曲。Spotify はログインしていないと調べられない
    private var song: CatalogSong? {
        guard let song = store.catalogSong, song.service.adapter.canBrowseCatalog else { return nil }
        return song
    }

    func body(content: Content) -> some View {
        if let song, let navigator {
            content
                .accessibilityHidden(true)
                // 文字をメニューのラベルにすると横に流れる動きが止まりうるので、透明なメニューを上に重ねる
                .overlay {
                    Menu {
                        Button("アルバムへ移動", systemImage: "square.stack") { navigator.open(.album(of: song)) }
                        Button("アーティストへ移動", systemImage: "music.mic") { navigator.open(.artist(of: song)) }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel(name)
                    .accessibilityHint("アルバムやアーティストへ移動します")
                    // 文字は細いので、押せる範囲を上下に少し広げる
                    .padding(.vertical, -6)
                }
        } else {
            content
        }
    }
}

struct PlayerMoreMenu: View {
    @Environment(SonosStore.self) private var store
    @Binding var panel: NowPlayingView.Panel
    var openSound: () -> Void = {}
    var saveQueue: () -> Void = {}
    @State private var confirmClear = false

    /// 共有シートの見出し。曲名と、画面に出ているジャケット画像を出す
    private var sharePreview: SharePreview<Image, Never> {
        let name = [store.displayTitle, store.displayArtist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        let artwork = store.displayArtworkURL.flatMap { ImageLoader.memoryImage(for: $0, pixels: 300) }
        return SharePreview(name, image: artwork.map { Image(uiImage: $0) } ?? Image(systemName: "music.note"))
    }

    var body: some View {
        Menu {
            if let url = store.shareURL {
                ShareLink(item: url, preview: sharePreview) {
                    Label("共有…", systemImage: "square.and.arrow.up")
                }
            }
            Button("サウンド設定（EQ・バランスなど）", systemImage: "slider.vertical.3", action: openSound)
            // 項目が多くメニューが長くなるので、時間の選択は 1 段下に折りたたむ
            Menu {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes)分") { store.setSleepTimer(minutes: minutes) }
                }
                Button("オフ") { store.setSleepTimer(minutes: nil) }
            } label: {
                Label("スリープタイマー", systemImage: "moon.zzz")
            }
            if store.lyrics.canRetranslate {
                Section("歌詞の翻訳") {
                    Button("翻訳をやり直す", systemImage: "arrow.clockwise") { store.lyrics.retranslate() }
                }
            }
            Button(store.groupMuted ? "ミュート解除" : "ミュート",
                   systemImage: store.groupMuted ? "speaker.wave.2" : "speaker.slash") {
                store.toggleMute()
            }
            if store.canSaveQueue {
                Button("キューをプレイリストとして保存…", systemImage: "text.badge.plus", action: saveQueue)
            }
            Button("キューを消去…", systemImage: "trash", role: .destructive) { confirmClear = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .glass(in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        // 丸の右端を、下のシークバーの右端にそろえる
        .padding(.trailing, -6)
        .accessibilityLabel("その他")
        // 消したキューは元に戻せないので、先に確かめる
        .alert("キューを消去しますか？", isPresented: $confirmClear) {
            Button("キャンセル", role: .cancel) {}
            Button("消去", role: .destructive) { store.clearQueue() }
        } message: {
            Text(store.queue.isEmpty ? "キューの曲をすべて消します。元に戻せません。"
                 : "キューの\(store.queue.count)曲をすべて消します。元に戻せません。")
        }
    }
}

// MARK: - Scrubber

struct ProgressScrubber: View {
    @Environment(SonosStore.self) private var store
    @Binding var showQuality: Bool
    @State private var scrubFraction: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let duration = store.duration
            let position = store.position(at: context.date)
            let shownPosition = scrubFraction.map { $0 * duration } ?? position

            VStack(spacing: 4) {
                if store.track?.isLive ?? true {
                    Capsule().fill(.white.opacity(0.22)).frame(height: 7).frame(height: 28)
                } else {
                    CapsuleSlider(
                        value: duration > 0 ? position / duration : 0,
                        onChange: { scrubFraction = $0 },
                        onEnd: { fraction in
                            store.seek(to: fraction * duration)
                            scrubFraction = nil
                        },
                        label: "再生位置",
                        spokenValue: "\(PlayerAccessibility.spokenTime(shownPosition))、全体\(PlayerAccessibility.spokenTime(duration))",
                        onAdjust: { forward in
                            store.seek(to: PlayerAccessibility.seekTarget(from: store.position(at: Date()), forward: forward,
                                                                          duration: duration))
                        })
                }
                ZStack {
                    HStack {
                        Text(store.track?.isLive ?? true ? "" : TimeFormat.display(shownPosition))
                        Spacer()
                        Text(store.track?.isLive ?? true ? "" : "-" + TimeFormat.display(max(0, duration - shownPosition)))
                    }
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(scrubFraction == nil ? Theme.playerSecondary : .white)
                    // 時間は再生位置のバーで読み上げる
                    .accessibilityHidden(true)

                    centerBadge
                }
                .frame(minHeight: 18)
                // 「Hi-Res Lossless」が左右の時間と重ならない大きさで止める
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
    }

    @ViewBuilder
    private var centerBadge: some View {
        if let quality = store.quality, quality.badge != nil {
            Button { showQuality = true } label: { QualityBadge(quality: quality) }
                .buttonStyle(.plain)
                .accessibilityHint("音質の詳細を表示します")
        } else if store.track?.isLive == true, store.track?.kind == .radio {
            Text("LIVE")
                .font(.caption2.weight(.heavy))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

// MARK: - Volume

struct VolumeBar: View {
    @Environment(SonosStore.self) private var store

    var body: some View {
        HStack(spacing: 12) {
            Button { store.toggleMute() } label: {
                Image(systemName: store.groupMuted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 13))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 見た目の位置（幅 20pt）は変えず、押せる範囲だけ 44pt に広げる
            .padding(.horizontal, -12)
            .padding(.vertical, -8)
            .accessibilityLabel(store.groupMuted ? "ミュートを解除" : "ミュート")
            CapsuleSlider(
                value: store.groupMuted ? 0 : Double(store.groupVolume) / 100,
                onBegin: { store.beginVolumeChange() },
                onChange: { store.setGroupVolume(Int(($0 * 100).rounded())) },
                onEnd: { store.setGroupVolume(Int(($0 * 100).rounded())) },
                label: "音量",
                spokenValue: store.groupMuted ? "ミュート中" : "\(store.groupVolume)%",
                onAdjust: { up in
                    store.beginVolumeChange()
                    store.setGroupVolume(PlayerAccessibility.volumeTarget(from: store.groupVolume, up: up))
                })
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13))
                .frame(width: 24)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Theme.playerSecondary)
    }
}

/// 歌詞・キューの欄の位置を、再生画面の座標で読む
private struct PanelFrameReader: ViewModifier {
    let frame: PanelFrame

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PullDownToClose<EmptyView>.space)) } action: { frame.rect = $0 }
    }
}

/// 歌詞・キューの欄の位置の入れ物。位置が変わっても画面を描き直さないよう、観測しない参照で持つ
private final class PanelFrame {
    var rect: CGRect = .zero
}

/// 左右のスワイプで曲を切り替える操作の状態。指に合わせて毎コマ変わる量は `SkipSwipeArea` だけが読み、
/// 再生画面の全体を描き直さないようにする
@Observable
final class SkipSwipe {
    enum Direction { case next, previous }

    /// ジャケットと曲名をずらす量
    var offset: CGFloat = 0
    /// スワイプを始められる場所（再生画面の座標）
    @ObservationIgnored var areas: [String: CGRect] = [:]

    func canStart(at point: CGPoint) -> Bool { areas.values.contains { $0.contains(point) } }
}

/// 左右にスワイプすると曲が切り替わる場所。指に合わせて中身を少し動かす
private struct SkipSwipeArea: ViewModifier {
    let swipe: SkipSwipe
    let id: String

    func body(content: Content) -> some View {
        content
            .offset(x: swipe.offset)
            .opacity(1 - min(abs(swipe.offset) / 320, 0.5))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PullDownToClose<EmptyView>.space)) } action: { swipe.areas[id] = $0 }
            .onDisappear { swipe.areas[id] = nil }
    }
}

/// 下へスワイプして閉じる入れ物。指に合わせて毎コマ変わる量はこの中だけで持ち、
/// 中身（再生画面）を描き直さないようにする（描き直すと実機で引っかかる）
private struct PullDownToClose<Content: View>: View {
    /// この位置で始めたドラッグを閉じる操作にしてよいか（中身の座標）
    let canStart: (CGPoint) -> Bool
    let close: () -> Void
    /// 左右のスワイプでの曲の切り替え。同じドラッグを最初の動きの向きで振り分け、閉じる操作と同時に働かないようにする
    let skipSwipe: SkipSwipe
    let canSkip: Bool
    let skip: (SkipSwipe.Direction) -> Void
    @ViewBuilder let content: Content

    /// 中身の座標の名前（中身の位置を測るのに使う）
    static var space: String { "nowPlaying" }

    /// 画面全体を下げている量
    @State private var pullDown: CGFloat = 0
    private enum Action { case close, skip, none }
    /// いまのドラッグで何をしているか（最初の動きの向きで決める。nil はまだ決めていない）
    @State private var action: Action?
    /// 操作を決めたときに、指がすでに動いていた量。指が少し動いてからドラッグと見なされるので、
    /// この分を引かないと、動き始めに画面がその分だけ動く
    @State private var dragStart: CGSize = .zero

    /// これより下げて離すか、勢いよく下へ払うと閉じる
    private let closeDistance: CGFloat = 140
    private let closePredicted: CGFloat = 400
    /// これより左右に動かして離すか、勢いよく払うと曲を切り替える
    private let skipDistance: CGFloat = 60
    private let skipPredicted: CGFloat = 160

    var body: some View {
        content
            // 角を丸める形は画面の端（安全領域の外）まで広げる。広げないと、背景の上下が切れて後ろの画面が見える
            .mask { RoundedRectangle(cornerRadius: pullDown > 0 ? 40 : 0, style: .continuous).ignoresSafeArea() }
            .offset(y: pullDown)
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if action == nil {
                            action = decide(value)
                            dragStart = value.translation
                        }
                        switch action {
                        case .close: pullDown = max(0, value.translation.height - dragStart.height)
                        // 指より少し遅れて動かし、引っぱっている感じを出す
                        case .skip: skipSwipe.offset = (value.translation.width - dragStart.width) * 0.45
                        default: break
                        }
                    }
                    .onEnded { value in
                        defer { action = nil }
                        switch action {
                        case .close:
                            if pullDown > closeDistance
                                || value.predictedEndTranslation.height - dragStart.height > closePredicted {
                                close()
                            } else {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { pullDown = 0 }
                            }
                        case .skip:
                            let width = value.translation.width
                            let predicted = value.predictedEndTranslation.width
                            // 払いながら戻したとき（動かした向きと勢いの向きが逆）は切り替えない
                            if width * predicted > 0, abs(width) > skipDistance || abs(predicted) > skipPredicted {
                                skip(width < 0 ? .next : .previous)
                            }
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { skipSwipe.offset = 0 }
                        default: break
                        }
                    }
            )
            // 2本指で音量を回し始めるとドラッグは打ち切られ、onEnded が来ない。ずれたまま残らないよう元に戻す
            .onChange(of: KnobState.shared.isTurning) { _, turning in
                guard turning, action != nil else { return }
                action = nil
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    pullDown = 0
                    skipSwipe.offset = 0
                }
            }
    }

    private func decide(_ value: DragGesture.Value) -> Action {
        let (width, height) = (value.translation.width, value.translation.height)
        if height > abs(width) { return canStart(value.startLocation) ? .close : .none }
        if abs(width) > abs(height), canSkip, skipSwipe.canStart(at: value.startLocation) { return .skip }
        return .none
    }
}
