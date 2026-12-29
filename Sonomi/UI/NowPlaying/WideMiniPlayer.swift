import SwiftUI

/// iPad の広い画面のミニプレイヤー。iPad の Apple Music と同じく、画面の下の中央に浮かぶカプセルに、
/// 左から再生の操作・曲・「…」と歌詞とキューのボタンを並べる
struct WideMiniPlayer: View {
    @Environment(SonosStore.self) private var store
    /// 再生画面で開く欄
    @Binding var panel: NowPlayingView.Panel
    let open: () -> Void

    @State private var showSound = false
    @State private var showSaveQueue = false

    var body: some View {
        HStack(spacing: 14) {
            transport
            song
            HStack(spacing: 4) {
                PlayerMoreMenu(panel: $panel, openSound: { showSound = true }, saveQueue: { showSaveQueue = true })
                    .padding(.trailing, 6)
                panelButton("歌詞", symbol: "quote.bubble", opens: .lyrics)
                panelButton("キュー", symbol: "list.bullet", opens: .queue)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: 64)
        .frame(maxWidth: LayoutSizes.miniPlayerWidth)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .contentShape(Capsule())
        .onTapGesture(perform: open)
        .glass(in: Capsule(), interactive: false)
        .padding(.horizontal, 40)
        .padding(.bottom, 8)
        .soundSheet(isPresented: $showSound)
        .saveQueuePrompt(isPresented: $showSaveQueue)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            PlayModeButton(mode: .shuffle)
            Group {
                button("前の曲", symbol: "backward.fill", size: 18) { store.previous() }
                button(store.isPlaying ? "一時停止" : "再生", symbol: store.isPlaying ? "pause.fill" : "play.fill", size: 26) {
                    store.togglePlayPause()
                }
                button("次の曲", symbol: "forward.fill", size: 18) { store.next() }
            }
            // テレビ・ライン入力には前後の曲がない（再生画面のボタンと同じ）
            .disabled(store.track?.kind == .tv || store.track?.kind == .lineIn)
            PlayModeButton(mode: .repeat)
        }
    }

    private var song: some View {
        HStack(spacing: 9) {
            ArtworkView(url: store.displayArtworkURL, cornerRadius: 6, seed: store.track?.title)
                .frame(width: 45, height: 45)
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(store.displayTitle ?? "再生停止中", leadingBleed: 8, trailingBleed: 12)
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 5) {
                    if let service = store.currentService, !store.isUnreachable {
                        Circle().fill(service.tint).frame(width: 5, height: 5)
                    }
                    MarqueeText(subtitle, leadingBleed: 4, trailingBleed: 12)
                        .font(.footnote)
                        .foregroundStyle(Theme.playerSecondary)
                }
            }
            .marqueeGroup()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("再生画面を開きます")
        .accessibilityAction { open() }
    }

    private var subtitle: String {
        if store.isUnreachable { return "スピーカーが応答しません" }
        if let artist = store.displayArtist, !artist.isEmpty { return artist }
        return store.selectedGroup?.name ?? "スピーカー未接続"
    }

    private func button(_ title: String, symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .contentShape(.hoverEffect, Circle())
                .hoverEffect()
        }
        .accessibilityLabel(title)
    }

    /// 再生画面を、その欄を開いた状態で出す
    private func panelButton(_ title: String, symbol: String, opens target: NowPlayingView.Panel) -> some View {
        button(title, symbol: symbol, size: 19) {
            panel = target
            open()
        }
        .accessibilityHint("再生画面で\(title)を開きます")
    }
}

/// ミニプレイヤーの置き場所。iPhone ではタブの上の欄、iPad の広い画面では画面の下の中央に浮かべる
struct MiniPlayerPlacement<Wide: View>: ViewModifier {
    let isWide: Bool
    /// サイドバーの幅。Apple Music と同じく、残りのページの中央に置く
    let leading: CGFloat
    let transition: Namespace.ID
    let open: () -> Void
    @ViewBuilder let wide: () -> Wide

    /// 画面のキーボードが出ているか。そのままだとキーボードの上に乗って、検索結果を隠してしまう
    @State private var keyboardIsUp = false

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabViewBottomAccessory(isEnabled: !isWide) { compact }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if isWide, !keyboardIsUp { wide().padding(.leading, leading).matchedTransitionSource(id: "miniPlayer", in: transition) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                    guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                          let screen = (note.object as? UIScreen)?.bounds else { return }
                    // 外付けキーボードのときに下に出る細い帯は、キーボードに数えない
                    keyboardIsUp = screen.intersection(frame).height > 150
                }
        } else {
            // 26.0 では欄を出し入れできないので、iPad でもタブの欄に置く
            content.tabViewBottomAccessory { compact }
        }
    }

    private var compact: some View {
        MiniPlayer(open: open).matchedTransitionSource(id: "miniPlayer", in: transition)
    }
}
