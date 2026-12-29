import SwiftUI

/// 棚のカードや、ページの上の大きなジャケットの大きさ。ウィンドウの幅で決める。
///
/// 機種ではなく幅で決めるので、iPad で Sonomi を細く表示しているときは iPhone と同じ大きさになる。
/// 行の中の小さなジャケットやボタン（44pt 前後）は、指の大きさに合わせたものなので、どの幅でも変えない
struct LayoutSizes: Equatable {
    /// 棚のカード（一辺）
    var tile: CGFloat = 160
    /// いちばんよく使う棚（お気に入り）のカード（一辺）
    var featuredTile: CGFloat = 200
    // 棚と一覧。iPad の値は、iPad の Apple Music の一覧の画面写真（1080×810pt、2026-12-28）で測ったもの

    /// ホームや一覧の左右の余白
    var pageMargin: CGFloat = 20
    /// カードとカードの間
    var coverSpacing: CGFloat = 16
    /// ジャケットを格子に並べるときの列の数（iPad だけ）
    var coverColumns = 2
    /// ジャケットと文字の間と、曲名とアーティスト名の間
    var coverTextTop: CGFloat = 8
    var coverTextSpacing: CGFloat = 8
    /// カードの下の文字を小さめにするか
    var smallCoverText = false

    /// アルバム・プレイリストのページの、上のジャケット（一辺）
    var headerArtwork: CGFloat = 270
    /// 広い画面の、アーティストのページの写真（直径）。iPhone では画面の幅いっぱいに出す
    var artistPhoto: CGFloat = 192
    /// iPad の広い画面か。操作ボタンの並びなどを、iPad の Apple Music に合わせる
    var isWide = false
    /// ホームの左上の部屋のボタンで、名前に使える幅。0 なら記号だけにする。
    /// 入りきらないボタンは、iPadOS が右上の「…」の中へ移してしまう
    var roomNameWidth: CGFloat = .infinity
    /// ウィンドウの幅（iPad の広い画面だけ）
    private var windowWidth: CGFloat = 0

    // 再生画面。iPad の値は、iPad の Apple Music の画面写真（1080×810pt、2026-12-28）と、
    // iPad ユーザガイドの縦向きの写真で測った、画面の幅に対する割合

    /// 左にジャケットと操作、右に歌詞・キューを並べるか
    var playerHasTwoColumns = false
    /// 画面の左右の余白
    var playerMargin: CGFloat = 26
    /// 2 列のときの、ジャケットと操作の列の幅
    var playerColumn: CGFloat = 0
    /// 歌詞の文字の大きさ（iPhone を 1 とした倍率）
    var lyricScale: CGFloat = 1
    /// 折り返した歌詞の行間と、歌詞の行どうしの間隔。
    /// iPhone の間隔は、Apple Music の画面録画（2026-12-05）で測った、行と行の文字の間（約 42pt）に合わせたもの
    var lyricLineSpacing: CGFloat = 4
    var lyricSpacing: CGFloat = 31
    /// いまの行の上端を置く高さ（歌詞の欄の上端から）
    var lyricActiveTop: CGFloat = 48
    /// いまの行の真ん中を置く高さ（歌詞の欄の高さに対する割合）。nil なら、上端を `lyricActiveTop` にそろえる
    var lyricActiveCenter: CGFloat?
    /// 歌っていない行の大きさ（歌っている行を 1 とした倍率）
    var lyricInactiveScale: CGFloat = 0.96
    /// いまの行から 1 行離れるごとのぼかしの強さと、その上限
    var lyricBlurStep: CGFloat = 0.6
    var lyricBlurLimit: CGFloat = 2.4
    /// 歌詞の行の、折り返す側に空ける幅
    var lyricTrailing: CGFloat = 28
    /// 歌詞の欄の上の端で、見え始めるところと、はっきり見えるところ（欄の高さに対する割合）
    var lyricFadeIn: ClosedRange<CGFloat> = 0...0.07
    /// 歌詞の欄の下の端で、薄くなり始めるところ（欄の高さに対する割合）
    var lyricFadeStart: CGFloat = 0.82
    /// 間奏の「•••」の、点の直径・点の間・全体の高さ
    var interludeDot: CGFloat = 12
    var interludeGap: CGFloat = 10
    var interludeHeight: CGFloat = 28
    /// 再生ボタンの直径と、その上下の余白、いちばん下のボタンの上の余白
    var playButton: CGFloat = 88
    var skipButton: CGFloat = 76
    var transportTop: CGFloat = 14
    var transportBottom: CGFloat = 14
    var bottomBarTop: CGFloat = 14
    /// シークバーと時間の間
    var timeSpacing: CGFloat = 4
    /// 再生中の大きなジャケットの、一辺の上限
    var artworkLimit: CGFloat = .infinity
    /// 歌詞・キューを開いたときの、上の小さなジャケット（一辺）
    var compactArtwork: CGFloat = 60
    /// iPad の広い画面での `pageMargin`
    static let widePageMargin: CGFloat = 34
    /// ミニプレイヤーの幅の上限（iPad）
    static let miniPlayerWidth: CGFloat = 690

    /// これより広ければ、カードを大きくする（iPhone の縦向きはいちばん広い機種で 440pt、iPad mini の縦は 744pt）
    private static let wideWidth: CGFloat = 700

    /// 再生画面を 2 列にできる幅（iPad mini の横は 1133pt）
    private static let twoColumnWidth: CGFloat = 900

    /// iPhone の幅での大きさ
    static let compact = LayoutSizes()

    init() {}

    /// - Parameter size: ウィンドウの大きさ（分かる前は 0）
    init(size: CGSize) {
        guard size.width >= Self.wideWidth else { return }
        pageMargin = Self.widePageMargin
        coverTextTop = 8
        coverTextSpacing = 1
        smallCoverText = true
        isWide = true
        windowWidth = size.width
        fitRoomName(width: size.width)
        playerHasTwoColumns = size.width >= Self.twoColumnWidth && size.width > size.height
        playerMargin = (size.width * (playerHasTwoColumns ? 0.048 : 0.094)).rounded()
        playerColumn = (size.width * 0.376).rounded()
        lyricScale = 1.5
        lyricLineSpacing = 17
        lyricSpacing = 38.5
        lyricActiveTop = 75
        lyricActiveCenter = playerHasTwoColumns ? 0.2925 : nil
        lyricInactiveScale = 0.985
        lyricBlurStep = 1.3
        lyricBlurLimit = 4
        lyricTrailing = 90
        lyricFadeStart = 0.76
        interludeDot = 14
        interludeGap = 9
        interludeHeight = 42
        lyricFadeIn = playerHasTwoColumns ? 0.04...0.13 : 0...0.07
        playButton = 64
        skipButton = 56
        transportTop = playerHasTwoColumns ? -2 : 6
        transportBottom = playerHasTwoColumns ? 13 : 22
        bottomBarTop = 30
        timeSpacing = -2
        artworkLimit = playerHasTwoColumns ? (playerColumn * 0.91).rounded() : .infinity
        compactArtwork = 72
        fitCovers(width: size.width)
    }

    /// アーティストのページのアルバムの棚。iPhone の Apple Music の画面写真（2026-12-29）で測ったもの。広い画面ではそのまま
    var artistShelf: LayoutSizes {
        guard !isWide else { return self }
        var sizes = self
        sizes.tile = 155
        sizes.coverSpacing = 12
        sizes.coverTextSpacing = 1
        sizes.smallCoverText = true
        return sizes
    }

    /// サイドバーを除いた、ページの幅に合わせる。再生画面はウィンドウ全体に出るので変わらない
    func page(width: CGFloat) -> LayoutSizes {
        guard isWide, width > 0 else { return self }
        var sizes = self
        sizes.fitCovers(width: width)
        // サイドバーが開いている間は、バーの中央にタブがない
        if width < windowWidth - 1 { sizes.roomNameWidth = .infinity }
        return sizes
    }

    /// 中央のタブの幅と、名前のほかに左側で使う幅（ウィンドウの操作ボタン、すき間、部屋のボタンの記号と余白）。
    /// iPad（第9世代）のシミュレータで測ったもの（2026-12-29）
    private static let tabBarWidth: CGFloat = 304
    private static let roomButtonExtras: CGFloat = 160
    /// これより狭ければ、名前がほとんど読めないので出さない
    private static let minimumRoomName: CGFloat = 60

    private mutating func fitRoomName(width: CGFloat) {
        let room = ((width - Self.tabBarWidth) / 2 - Self.roomButtonExtras).rounded(.down)
        roomNameWidth = room < Self.minimumRoomName ? 0 : room
    }

    /// 1 列の幅の下限。画面写真の列の数（1080pt で 5 列、810pt と、サイドバーの横の 760pt で 4 列）になる値
    private static let coverMinimum: CGFloat = 156
    /// 棚の右端に見せる、次のカードと手前の間隔を合わせた幅
    private static let shelfPeek: CGFloat = 36

    private mutating func fitCovers(width: CGFloat) {
        coverSpacing = width >= 1000 ? 20 : 16
        coverColumns = max(2, Int((width - pageMargin * 2 + coverSpacing) / (Self.coverMinimum + coverSpacing)))
        let room = width - pageMargin - Self.shelfPeek
        tile = (room / CGFloat(coverColumns) - coverSpacing).rounded(.down)
        featuredTile = (room / CGFloat(max(1, coverColumns - 1)) - coverSpacing).rounded(.down)
        // 画面写真では 300pt。幅が足りないときだけ、題名とボタンの場所を残して縮める
        headerArtwork = min(300, (width * 0.4).rounded())
    }

    /// いまの行の上端を置く高さ（歌詞の欄の上端から）
    func lyricTop(lineHeight: CGFloat, viewport: CGFloat) -> CGFloat {
        guard let lyricActiveCenter else { return lyricActiveTop }
        return max(0, viewport * lyricActiveCenter - lineHeight / 2)
    }
}

extension EnvironmentValues {
    @Entry var layoutSizes = LayoutSizes.compact
}

/// サイドバーを除いたページの、横の位置と幅。
/// 高さは持たない。キーボードが出て高さが変わるたびにルート画面を作り直すと、タブが組み直されて検索欄の入力が外れ、
/// キーボードが閉じてまた高さが変わる、を繰り返して固まる
struct PageSpan: Equatable {
    var leading: CGFloat = 0
    var width: CGFloat = 0

    init() {}
    init(_ frame: CGRect) {
        leading = frame.minX
        width = frame.width
    }
}

// MARK: シートと吹き出し

extension View {
    /// 押したボタンのそばに吹き出しで出す（iPad の標準の出し方）。
    /// iPhone や細いウインドウでは、同じ中身が下からのシートになる。
    /// 切り替えは OS に任せる。吹き出しとシートを別々に付けると、開いたまま幅を変えたあと、どちらも開かなくなる
    func popoverOrSheet(isPresented: Binding<Bool>, height: CGFloat = 520, detents: Set<PresentationDetent>,
                        @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(PopoverOrSheet(isPresented: isPresented, height: height, detents: detents, popover: content))
    }

    /// シートの高さ。広い画面では付けない（付けると、中央ではなく画面の下に寄って出る）
    func compactDetents(_ detents: Set<PresentationDetent>) -> some View { modifier(CompactDetents(detents: detents)) }
}

private struct PopoverOrSheet<Popover: View>: ViewModifier {
    @Environment(\.horizontalSizeClass) private var widthClass
    @Binding var isPresented: Bool
    let height: CGFloat
    let detents: Set<PresentationDetent>
    @ViewBuilder let popover: () -> Popover

    func body(content: Content) -> some View {
        content.popover(isPresented: $isPresented) {
            popover()
                .environment(\.isInPopover, widthClass == .regular)
                .frame(idealWidth: 390, maxWidth: .infinity, idealHeight: height, maxHeight: .infinity)
                .presentationDetents(detents)
        }
    }
}

extension EnvironmentValues {
    /// 吹き出しの中か。外を押せば閉じるので「完了」のボタンを出さない
    @Entry var isInPopover = false
}

private struct CompactDetents: ViewModifier {
    @Environment(\.layoutSizes) private var sizes
    let detents: Set<PresentationDetent>

    func body(content: Content) -> some View {
        content.presentationDetents(sizes.isWide ? [.large] : detents)
    }
}
