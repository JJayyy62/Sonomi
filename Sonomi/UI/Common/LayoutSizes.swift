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
    /// アルバム・プレイリストのページの、上のジャケット（一辺）
    var headerArtwork: CGFloat = 250
    /// アーティストのページの写真（直径）
    var artistPhoto: CGFloat = 200
    /// iPad の広い画面か。操作ボタンの並びなどを、iPad の Apple Music に合わせる
    var isWide = false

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
    /// ミニプレイヤーの幅の上限（iPad）
    static let miniPlayerWidth: CGFloat = 690

    /// これより広ければ、カードを大きくする（iPhone の縦向きはいちばん広い機種で 440pt、iPad mini の縦は 744pt）
    private static let wideWidth: CGFloat = 700

    /// 再生画面を 2 列にできる幅（iPad mini の横は 1133pt）
    private static let twoColumnWidth: CGFloat = 900

    /// iPhone の幅での大きさ
    static let compact = LayoutSizes()

    /// 「再生」「シャッフル」のように、横に並べて幅いっぱいに広げるボタンの、幅の上限
    static let buttonRowMaxWidth: CGFloat = 440

    init() {}

    /// - Parameter size: ウィンドウの大きさ（分かる前は 0）
    init(size: CGSize) {
        guard size.width >= Self.wideWidth else { return }
        tile = 190
        featuredTile = 230
        headerArtwork = 300
        artistPhoto = 240
        isWide = true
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
