import SwiftUI

/// ジャケットを格子に並べる一覧。iPad の広い画面で、アルバムやプレイリストの一覧に使う（iPad の Apple Music と同じ）
struct CoverGrid<Content: View>: View {
    @Environment(\.layoutSizes) private var sizes
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: sizes.coverSpacing, alignment: .top), count: sizes.coverColumns),
                      // 段の間隔（ジャケットの上端から次の上端まで）が、画面写真の 247pt になる値
                      spacing: 18) {
                content
            }
            .padding(.horizontal, sizes.pageMargin)
            .padding(.vertical, 8)
        }
        .background(Theme.ink.ignoresSafeArea())
    }
}

/// ジャケットの大きさ。棚では決まった大きさ、`CoverGrid` の中（nil）では列の幅いっぱいにする
struct CoverSize: ViewModifier {
    let side: CGFloat?

    func body(content: Content) -> some View {
        if let side {
            content.frame(width: side, height: side)
        } else {
            content.frame(maxWidth: .infinity)
        }
    }
}

/// ジャケットと、その下の題名・アーティスト名。`side` が nil なら `CoverGrid` の列の幅いっぱいにする
struct CoverLabel: View {
    @Environment(\.layoutSizes) private var sizes
    let title: String
    let subtitle: String?
    let artworkURL: URL?
    var side: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: sizes.coverTextTop) {
            ArtworkView(url: artworkURL, cornerRadius: 10, seed: title)
                .modifier(CoverSize(side: side))
            VStack(alignment: .leading, spacing: sizes.coverTextSpacing) {
                TileText(text: title)
                if let subtitle, !subtitle.isEmpty { TileText(text: subtitle, secondary: true) }
            }
        }
        .frame(width: side, alignment: .leading)
        .frame(maxWidth: side == nil ? .infinity : nil, alignment: .leading)
    }
}

/// Sonos のアルバム・プレイリスト（Sonos プレイリスト、ミュージックライブラリのアルバム）のタイル
struct BrowseTile: View {
    @Environment(SonosStore.self) private var store
    let item: DIDLItem

    var body: some View {
        NavigationLink(value: AppRoute.browse(title: item.title, id: item.id, container: item)) {
            CoverLabel(title: item.title, subtitle: item.artist, artworkURL: item.artworkURL(host: store.artworkHost))
        }
        .buttonStyle(PressableStyle())
    }
}

/// アルバム／プレイリストの表紙。`fallbacks`（`TrackArtwork.fallbackCovers`）があれば代わりに出し、4 枚なら 2×2 に並べる
struct CoverArtwork: View {
    let url: URL?
    var fallbacks: [URL] = []
    let cornerRadius: CGFloat
    let seed: String

    var body: some View {
        if fallbacks.count == 4 {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach([0, 2], id: \.self) { row in
                    GridRow {
                        ArtworkView(url: fallbacks[row], cornerRadius: 0, seed: seed)
                        ArtworkView(url: fallbacks[row + 1], cornerRadius: 0, seed: seed)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ArtworkView(url: fallbacks.first ?? url, cornerRadius: cornerRadius, seed: seed)
        }
    }
}

/// iPad のホームの、いちばん上の棚のカード。iPad の Apple Music の「あなたへのピックアップ」と同じく、
/// ジャケットの色を敷いた縦長のカードに、ジャケットと文字を収める
struct FeaturedCard<Caption: View>: View {
    let title: String
    let artworkURL: URL?
    /// サービスが決めた、`artworkURL` の背景色。なければ画像から決める
    var artworkColor: String?
    var fallbackCovers: [URL] = []
    let width: CGFloat
    @ViewBuilder let caption: Caption

    @State private var extracted = Color(white: 0.2)

    private var color: Color {
        (fallbackCovers.isEmpty ? ArtworkPalette.pageColor(hex: artworkColor) : nil) ?? extracted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverArtwork(url: artworkURL, fallbacks: fallbackCovers, cornerRadius: 6, seed: title)
                .frame(width: width - 32, height: width - 32)
            Spacer(minLength: 8)
            caption
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: width, height: (width * 4 / 3).rounded(), alignment: .leading)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task(id: fallbackCovers.first ?? artworkURL) {
            let palette = await ArtworkPalette.load(from: fallbackCovers.first ?? artworkURL)
            // 画像を出せないときは、名前から作ったカバーと同じ色にする
            extracted = palette == .fallback ? GeneratedCover.color(for: title) : palette.pageColor
        }
    }
}

/// 行の長押しメニュー。Apple Music と同じく、行の右端の「…」からも開ける
private struct RowMenu<Items: View>: ViewModifier {
    let showsButton: Bool
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if showsButton {
            HStack(spacing: 15) {
                content
                Menu(content: items) {
                    Image(systemName: "ellipsis")
                        .font(.subheadline)
                        .foregroundStyle(Theme.playerSecondary)
                        .frame(width: 30, height: 44)
                        .contentShape(Rectangle())
                }
                // 上に向かって開くときも、並びを逆さにしない
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel("その他")
            }
            .contextMenu(menuItems: items)
        } else {
            content.contextMenu(menuItems: items)
        }
    }
}

extension View {
    func rowMenu(showsButton: Bool = true, @ViewBuilder _ items: @escaping () -> some View) -> some View {
        modifier(RowMenu(showsButton: showsButton, items: items))
    }

    /// アルバムやプレイリストの曲の行。行の高さと区切り線の位置を Apple Music に合わせる
    func trackListRow(numbered: Bool) -> some View {
        frame(minHeight: numbered ? 52 : 56)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            .listRowSeparatorTint(.white.opacity(0.2))
            .listRowBackground(Color.clear)
            .alignmentGuide(.listRowSeparatorLeading) { _ in numbered ? 31 : 60 }
    }
}
