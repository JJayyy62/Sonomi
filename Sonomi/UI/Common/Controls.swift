import SwiftUI

/// 触ると太くなるカプセル型スライダー（相対ドラッグ）
struct CapsuleSlider: View {
    /// 0...1
    var value: Double
    var onBegin: () -> Void = {}
    var onChange: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }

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
        .frame(height: 28)
    }
}

/// 押すと少し沈むボタン
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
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
    }
}

/// 歌詞・キューボタンなどのトグル
struct PanelToggleButton: View {
    let symbol: String
    let isOn: Bool
    /// 右上に小さく重ねる記号（キューのボタンでシャッフル・リピート中を知らせる）
    var badgeSymbols: [String] = []
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(isOn ? Theme.onAccent : Color.white.opacity(0.75))
                .frame(width: 40, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.clear)))
                .overlay(alignment: .topTrailing) {
                    if !badgeSymbols.isEmpty {
                        // Apple Music と同じく、バッジの左下がアイコンの右上の角に接する位置に置く。
                        // 右端をそろえるので、記号が 2 つになると左（アイコン側）へ広がる
                        badge
                            .offset(x: 10, y: -10.5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .buttonStyle(.plain)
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
    let symbol: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isOn ? Theme.onAccent : Color.white.opacity(0.8))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(Capsule().fill(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.1))))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.2), value: isOn)
    }
}

/// アルバム画面の「再生」「シャッフル」ボタン。primary はアンバーで塗りつぶす
struct PillButton: View {
    let title: String
    let symbol: String
    var primary = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(primary ? Theme.onAccent : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(primary ? Theme.accent : Theme.surfaceRaised))
                .overlay(Capsule().strokeBorder(primary ? .clear : Theme.hairline))
        }
        .buttonStyle(PressableStyle())
    }
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.surfaceRaised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35)))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .padding(.horizontal, 24)
            .padding(.top, 8)
    }
}

struct ToastOverlay: ViewModifier {
    @Environment(SonosStore.self) private var store

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast = store.toast {
                ToastView(text: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.toast)
    }
}

extension View {
    func sonosToast() -> some View { modifier(ToastOverlay()) }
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

    var body: some View {
        HStack(spacing: 12) {
            if let leadingNumber {
                Text(String(format: "%02d", leadingNumber))
                    .font(Theme.label(13))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(minWidth: 24, alignment: .center)
            } else {
                ArtworkView(url: artworkURL, cornerRadius: 10, seed: title)
                    .frame(width: 48, height: 48)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title).lineLimit(1)
                    if explicit { ExplicitBadge() }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(Theme.label(12)).foregroundStyle(Theme.textTertiary)
            }
        }
        .contentShape(Rectangle())
    }
}
