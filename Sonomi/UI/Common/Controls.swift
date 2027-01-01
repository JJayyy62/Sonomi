import SwiftUI

/// 触ると太くなるカプセル型スライダー（相対ドラッグ）
struct CapsuleSlider: View {
    /// 0...1
    var value: Double
    var onBegin: () -> Void = {}
    var onChange: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }
    /// VoiceOver で読む名前と値
    let label: String
    let spokenValue: String
    /// VoiceOver の上下スワイプ（true で増やす）
    let onAdjust: (Bool) -> Void

    @State private var dragValue: Double?
    @State private var startValue = 0.0

    var body: some View {
        GeometryReader { geometry in
            let shown = min(1, max(0, dragValue ?? value))
            let editing = dragValue != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white.opacity(editing ? 0.95 : 0.7))
                    .frame(width: shown * geometry.size.width)
            }
            .frame(height: editing ? 12 : 7)
            .clipShape(Capsule())
            .scaleEffect(x: editing ? 1.025 : 1, y: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if dragValue == nil {
                            startValue = value
                            onBegin()
                        }
                        let width = max(geometry.size.width, 1)
                        let next = min(1, max(0, startValue + gesture.translation.width / width))
                        dragValue = next
                        onChange(next)
                    }
                    .onEnded { _ in
                        onEnd(dragValue ?? value)
                        dragValue = nil
                    }
            )
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: editing)
        }
        // 見た目の間隔は 28pt のまま、押せる範囲を 44pt に広げる
        .frame(height: 44)
        .padding(.vertical, -8)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onAdjust(true)
            case .decrement: onAdjust(false)
            @unknown default: break
            }
        }
    }
}

/// 押すと少し沈むボタン
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
            // iPad でトラックパッドやマウスのポインタを重ねたときの反応
            .hoverEffect()
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension View {
    /// Liquid Glass の板。tint を渡すとその色のガラスになる。ボタンに付けると押したときに光って膨らむ
    func glass<S: Shape>(_ tint: Color? = nil, in shape: S, interactive: Bool = true) -> some View {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return glassEffect(interactive ? glass.interactive() : glass, in: shape)
    }

    /// カプセル形の Liquid Glass
    func glassCapsule(_ tint: Color? = nil, interactive: Bool = true) -> some View {
        glass(tint, in: Capsule(), interactive: interactive)
    }
}

/// 押すと円形のハイライトが出る再生ボタン
struct TransportButtonStyle: ButtonStyle {
    var size: CGFloat = 76

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.14 : 0)))
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
            .contentShape(Circle())
            .contentShape(.hoverEffect, Circle())
            .hoverEffect()
    }
}

/// 歌詞・キューボタンなどのトグル
struct PanelToggleButton: View {
    let title: String
    let symbol: String
    let isOn: Bool
    /// 右上に小さく重ねる記号（キューのボタンでシャッフル・リピート中を知らせる）
    var badgeSymbols: [String] = []
    let action: () -> Void
    @Environment(\.layoutSizes) private var sizes

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(isOn ? Theme.onAccent : Theme.playerSecondary)
                .frame(width: sizes.isWide ? 38 : 40, height: sizes.isWide ? 38 : 34)
                // 開いている間だけ、ラベンダーのガラスを敷く（iPad の Apple Music では丸）
                .background {
                    if isOn, sizes.isWide {
                        Color.clear.glass(Theme.accent, in: Circle())
                    } else if isOn {
                        Color.clear.glass(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !badgeSymbols.isEmpty {
                        // Apple Music と同じく、バッジの左下がアイコンの右上の角に接する位置に置く。
                        // 右端をそろえるので、記号が 2 つになると左（アイコン側）へ広がる
                        badge
                            .offset(x: 10, y: -10.5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .contentShape(.hoverEffect, Circle())
                .hoverEffect()
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -2)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: isOn)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: badgeSymbols)
    }

    private var badge: some View {
        HStack(spacing: 2) {
            ForEach(badgeSymbols, id: \.self) { name in
                Image(systemName: name)
            }
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(Theme.onAccent)
        .padding(.horizontal, 4)
        .frame(minWidth: 20, minHeight: 20)
        // パネルを開いてボタンがラベンダーになっても見分けられるよう、そのときは白にする
        .background(Capsule().fill(isOn ? Color.white : Theme.accent))
        // ボタンの枠に合わせて縮められず、記号 2 つ分の幅に広がるようにする
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// シャッフル / リピートのチップ
struct ModeChip: View {
    let title: String
    let symbol: String
    let isOn: Bool
    /// 読み上げる状態（オン・オフ・1曲など）
    let spokenValue: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isOn ? Theme.onAccent : Color.white.opacity(0.8))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .glassCapsule(isOn ? Theme.accent : nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
        .animation(.easeOut(duration: 0.2), value: isOn)
    }
}

struct ToastView: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassCapsule(interactive: false)
            .padding(.horizontal, 24)
            .padding(.top, 8)
    }
}

/// 短い知らせ（トースト）を出せる画面。シートの裏に隠れないよう、いちばん手前の画面にだけ出す
@MainActor @Observable
final class ToastHosts {
    static let shared = ToastHosts()
    private var stack: [UUID] = []

    func appear(_ id: UUID) {
        stack.removeAll { $0 == id }
        stack.append(id)
    }

    func disappear(_ id: UUID) { stack.removeAll { $0 == id } }

    func isFront(_ id: UUID) -> Bool { stack.last == id }
}

struct ToastOverlay: ViewModifier {
    @Environment(SonosStore.self) private var store
    @State private var id = UUID()
    /// 追加できた知らせを下に出すときの、下からの距離。nil なら、ほかの知らせと同じく上に出す
    let doneInset: CGFloat?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { toast(atBottom: false) }
            .overlay(alignment: .bottom) { toast(atBottom: true).padding(.bottom, doneInset ?? 0) }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.toast)
        .onAppear { ToastHosts.shared.appear(id) }
        .onDisappear { ToastHosts.shared.disappear(id) }
    }

    @ViewBuilder
    private func toast(atBottom: Bool) -> some View {
        if let text = store.toast, ToastHosts.shared.isFront(id), atBottom == (store.toastSymbol != nil && doneInset != nil) {
            ToastView(text: text, symbol: store.toastSymbol)
                .transition(atBottom ? .opacity : .move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// 短い知らせを出せるようにする。操作の結果を知らせるシートにも付ける
    func sonosToast(doneInset: CGFloat? = nil) -> some View { modifier(ToastOverlay(doneInset: doneInset)) }
}

/// Explicit（E マーク）。曲名の横に置く
struct ExplicitBadge: View {
    var font: Font = .caption
    var color: Color = Theme.textTertiary

    var body: some View {
        Image(systemName: "e.square.fill")
            .font(font)
            .foregroundStyle(color)
            .fixedSize()
            .accessibilityLabel("Explicit")
    }
}

/// トラックの行（ライブラリ・検索・アルバム共通）
struct TrackRow: View {
    let title: String
    var subtitle: String?
    var artworkURL: URL?
    var leadingNumber: Int?
    var trailing: String?
    /// Explicit（E マーク）を曲名の横に出す
    var explicit = false
    /// Apple Music のアルバムとアーティストのページの、小さめの文字にする（番号の付く行は、いつもこの大きさ）
    var dense = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutSizes) private var sizes

    private var isDense: Bool { dense || leadingNumber != nil }

    var body: some View {
        HStack(spacing: isDense && leadingNumber != nil ? 7 : 12) {
            if let leadingNumber {
                Text("\(leadingNumber)")
                    .font(isDense ? .subheadline.monospacedDigit() : Theme.label(.footnote))
                    .foregroundStyle(isDense ? Theme.textSecondary : Theme.textTertiary)
                    .frame(minWidth: 24, alignment: .center)
            } else {
                ArtworkView(url: artworkURL, cornerRadius: isDense ? 6 : 10, seed: title)
                    .frame(width: 48, height: 48)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    // 文字を大きくしているときは、1 行だと数文字しか見えない
                    Text(title).font(isDense ? .subheadline : .body).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    if explicit { ExplicitBadge() }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(isDense ? .caption : .subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // Apple Music と同じく、iPhone のアルバムの行には長さを出さない
            if let trailing, !typeSize.isAccessibilitySize, sizes.isWide || !isDense {
                Text(trailing)
                    .font(isDense ? .subheadline.monospacedDigit() : Theme.label(.caption))
                    .foregroundStyle(isDense ? Theme.textSecondary : Theme.textTertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// 1 行の文字列。幅に収まらないときだけ、ゆっくり横に流して全体を見せる（Apple Music の再生画面と同じ）。
///
/// - 収まるときはふつうの Text と同じ（同じ幅を取り、横に並べたものもその右に付く）
/// - 収まらないときは、先頭を見せたまま少し止まり、左へ流れて、後ろに続けた同じ文字列の先頭が元の位置に来たら
///   また止まる（繰り返す）。流れている間だけ左端もぼかす
/// - `.marqueeGroup()` を付けたビューの中の MarqueeText（曲名とアーティスト名など）は、一緒に止まり、一緒に流れ始める。
///   短い方は先に一周し終え、いちばん長いものが一周し終えるのを待ってから、またそろって止まる
/// - フォントや色は、ふつうの Text と同じく外から付ける
struct MarqueeText: View {
    let text: String
    /// 流れる速さ（pt/秒）
    var speed: CGFloat = 30
    /// 文字列と、後ろに続けた同じ文字列の間隔
    var gap: CGFloat = 40
    /// 流れる文字を、枠の外の余白（画面の端まで）にどれだけはみ出して見せるか。ぼかしはこの余白の中に置く
    var leadingBleed: CGFloat = 0
    var trailingBleed: CGFloat = 0

    @Environment(MarqueeGroup.self) private var sharedGroup: MarqueeGroup?
    /// `.marqueeGroup()` の外で使われたとき、自分だけで回す
    @State private var ownGroup = MarqueeGroup()

    init(_ text: String, speed: CGFloat = 30, gap: CGFloat = 40,
         leadingBleed: CGFloat = 0, trailingBleed: CGFloat = 0) {
        self.text = text
        self.speed = speed
        self.gap = gap
        self.leadingBleed = leadingBleed
        self.trailingBleed = trailingBleed
    }

    var body: some View {
        // 文字列が変わったら（曲が変わったときなど）作り直して、流れている途中の位置やアニメーションを持ち越さない
        MarqueeLine(text: text, speed: speed, gap: gap, leadingBleed: leadingBleed, trailingBleed: trailingBleed,
                    group: sharedGroup ?? ownGroup)
            .id(text)
            .task(id: sharedGroup == nil ? ownGroup.signature : nil) {
                // まとめ役が無いときは自分で回す
                guard sharedGroup == nil else { return }
                await ownGroup.run()
            }
    }
}

private struct MarqueeLine: View {
    let text: String
    let speed: CGFloat
    let gap: CGFloat
    let leadingBleed: CGFloat
    let trailingBleed: CGFloat
    let group: MarqueeGroup

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var id = UUID()
    @State private var available: CGFloat = 0
    @State private var fullWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    /// 流れている途中か（一周し終えて、ほかの MarqueeText を待っている間は false）
    @State private var moving = false

    /// 端をぼかす幅
    private let fade: CGFloat = 14

    /// 「視差効果を減らす」では流さず、ふつうの Text と同じく末尾を省略する
    private var overflows: Bool { !reduceMotion && fullWidth > available + 0.5 && available > 0 }
    private var distance: CGFloat { fullWidth + gap }
    /// 一周にかかる時間（収まるときは nil）
    private var duration: Double? { overflows ? Double(distance / speed) : nil }

    var body: some View {
        // 幅を決めるのは、ふつうの 1 行の Text（収まらなければ縮む）
        Text(text)
            .lineLimit(1)
            .opacity(overflows ? 0 : 1)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { available = $0 }
            // 省略しないときの幅
            .background(alignment: .leading) {
                Text(text)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { fullWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if overflows {
                    HStack(spacing: gap) {
                        Text(text).lineLimit(1).fixedSize()
                        Text(text).lineLimit(1).fixedSize()
                    }
                    .offset(x: offset)
                    // 枠の外の余白にもはみ出して見せ、ぼかしは余白（画面の端寄り）に置く
                    .padding(.leading, leadingBleed)
                    .frame(width: available + leadingBleed + trailingBleed, alignment: .leading)
                    .clipped()
                    .mask {
                        HStack(spacing: 0) {
                            // 止まっている間は左端をぼかさない
                            LinearGradient(colors: [moving ? .clear : .black, .black],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: max(fade, leadingBleed))
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: max(fade, trailingBleed))
                        }
                        .animation(.easeOut(duration: 0.3), value: moving)
                    }
                    .offset(x: -leadingBleed)
                    .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            // 一周の時間をまとめ役に知らせる（文字列や幅が変わったら、そろえて最初から回し直す）
            .onChange(of: duration, initial: true) { _, value in group.set(value, for: id) }
            .onDisappear { group.set(nil, for: id) }
            .onChange(of: group.cycle) { _, _ in
                if group.isMoving { start() } else { reset() }
            }
    }

    private func start() {
        guard let duration else { return }
        moving = true
        withAnimation(.linear(duration: duration)) {
            offset = -distance
        } completion: {
            // 一周し終えた（後ろの同じ文字列の先頭が元の位置に来ている）。止まっているときと同じ見た目にする
            moving = false
        }
    }

    /// 後ろの同じ文字列が元の位置に来ているので、見た目を変えずに先頭へ戻す
    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { offset = 0 }
        moving = false
    }
}

/// 一緒に流す MarqueeText のまとめ役。止まる → そろって流れ始める → いちばん長いものが一周する、を繰り返す
@Observable
final class MarqueeGroup {
    /// 流し始めるまで止めておく時間（秒）
    let pause: Double
    /// 流れているか
    private(set) var isMoving = false
    /// 止まる・流れ始めるたびに増える（各 MarqueeText はこれを見て動く）
    private(set) var cycle = 0
    /// 収まらない MarqueeText ごとの、一周にかかる時間
    private var durations: [UUID: Double] = [:]

    init(pause: Double = 5) { self.pause = pause }

    /// 顔ぶれと一周の時間。これが変わったら最初（止まった状態）から回し直す
    var signature: String {
        durations.sorted { $0.key.uuidString < $1.key.uuidString }
            .map { "\($0.key):\(Int($0.value * 10))" }.joined(separator: ",")
    }

    func set(_ duration: Double?, for id: UUID) {
        guard durations[id] != duration else { return }
        durations[id] = duration
    }

    @MainActor
    func run() async {
        stop()
        while !Task.isCancelled, let longest = durations.values.max() {
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { break }
            isMoving = true
            cycle += 1
            try? await Task.sleep(for: .seconds(longest))
            guard !Task.isCancelled else { break }
            stop()
        }
    }

    private func stop() {
        guard isMoving else { return }
        isMoving = false
        cycle += 1
    }
}

extension View {
    /// 中の MarqueeText をそろえて流す（曲名とアーティスト名の開始を合わせる）
    func marqueeGroup(pause: Double = 5) -> some View {
        modifier(MarqueeGroupModifier(group: MarqueeGroup(pause: pause)))
    }
}

private struct MarqueeGroupModifier: ViewModifier {
    @State var group: MarqueeGroup

    func body(content: Content) -> some View {
        content
            .environment(group)
            .task(id: group.signature) { await group.run() }
    }
}
