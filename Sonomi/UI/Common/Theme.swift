import SwiftUI

/// Sonomi のデザイントークン
///
/// ダークモードの Apple Music に近い黒基調。色と動きは音楽（ジャケット・歌詞）のためにとっておき、
/// 基本色のラベンダー #B4A7F5 は「選択中」と「主要なボタン」だけに使う
enum Theme {
    /// 基本色（#B4A7F5 ラベンダー）
    static let accent = Color(red: 180 / 255, green: 167 / 255, blue: 245 / 255)
    /// 歌っている行の歌詞の色（基本色を少し濃くしたラベンダー #9D8CF5）。
    /// 歌っていない部分はこの色を薄くして描くので、基本色のままより歌ったところとの差がはっきりする
    static let lyricAccent = Color(red: 157 / 255, green: 140 / 255, blue: 245 / 255)
    /// 基本色の上に載せる文字色（ラベンダーの最も濃い色）
    static let onAccent = Color(red: 0.11, green: 0.09, blue: 0.22)

    /// 画面の地
    static let ink = Color(red: 0.0, green: 0.0, blue: 0.0)
    /// カード・ドック（iOS のダークモードの二次背景）
    static let surface = Color(red: 0.11, green: 0.11, blue: 0.118)
    /// カードの上の要素・押したとき
    static let surfaceRaised = Color(red: 0.173, green: 0.173, blue: 0.18)
    /// 細い境界線
    static let hairline = Color.white.opacity(0.08)

    /// 黒地・カードの上で 4.5:1 以上になる濃さ
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.55)
    /// 再生画面の控えめな文字。ジャケットの色の上でも読めるよう、黒地のときより濃くする
    static let playerSecondary = Color.white.opacity(0.8)

    /// 小さなラベル・数字（時間や音量）用。数字は桁幅をそろえる。文字サイズの設定に合わせて大きくなる
    static func label(_ style: Font.TextStyle = .caption2) -> Font {
        .system(style, weight: .semibold).monospacedDigit()
    }
}

extension Color {
    /// 既存コードとの互換用。中身は Theme.accent
    static let appAccent = Theme.accent
}

/// 一覧画面（List）の背景を墨色にそろえる
struct InkListBackground: ViewModifier {
    @Environment(\.layoutSizes) private var sizes
    /// 行を角丸の枠にまとめた一覧（ライブラリの入り口）か
    var grouped = false
    /// アルバムなどのページで、色を敷くジャケット
    var artwork: URL?
    /// サービスが決めた、そのジャケットの背景色。なければ画像から決める
    var artworkColor: String?
    @State private var extracted = Theme.ink

    private var tint: Color { ArtworkPalette.pageColor(hex: artworkColor) ?? extracted }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .safeAreaPadding(.horizontal, margin)
            .background(tint.ignoresSafeArea().animation(.easeOut(duration: 0.3), value: tint))
            .task(id: artwork) {
                guard let artwork else { return }
                extracted = await ArtworkPalette.load(from: artwork).pageColor
            }
    }

    /// 広い画面で、ホームや一覧の余白にそろえる。一覧の行はもともと 20pt 空いているので、足りない分だけ足す。
    /// `contentMargins` ではサイドバーの幅に吸収されて左だけ狭くなるので、安全領域に足す
    private var margin: CGFloat { sizes.pageMargin - LayoutSizes.compact.pageMargin }
}

extension View {
    func inkBackground(grouped: Bool = false, artwork: URL? = nil, artworkColor: String? = nil) -> some View {
        modifier(InkListBackground(grouped: grouped, artwork: artwork, artworkColor: artworkColor))
    }

    /// シートの中の一覧。地を塗らず、iOS 26 のシート（Liquid Glass）の背景をそのまま見せる
    func sheetBackground() -> some View { scrollContentBackground(.hidden) }
}
