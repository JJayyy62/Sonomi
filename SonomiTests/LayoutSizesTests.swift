import Foundation
import Testing
@testable import Sonomi

/// 棚のカードや大きなジャケットの大きさを、ウィンドウの幅で決めること
struct LayoutSizesTests {
    /// iPhone（いちばん広い機種で 440pt）と、iPad で細く表示したとき
    @Test func narrowWindowsUseThePhoneSizes() {
        for width in [0, 320, 390, 440, 507] as [CGFloat] {
            #expect(LayoutSizes(size: CGSize(width: width, height: 900)) == .compact)
        }
    }

    /// iPad mini の縦（744pt）から 13 インチの横（1376pt）まで
    @Test func wideWindowsUseLargerSizes() {
        for width in [744, 834, 1032, 1376] as [CGFloat] {
            let sizes = LayoutSizes(size: CGSize(width: width, height: 1000))
            #expect(sizes.tile > LayoutSizes.compact.tile)
            #expect(sizes.featuredTile > sizes.tile)
            #expect(sizes.headerArtwork > LayoutSizes.compact.headerArtwork)
            #expect(sizes.artistPhoto > LayoutSizes.compact.artistPhoto)
            // 棚には、次のカードがあると分かるよう、いつも 3 枚より多く見える
            #expect(width / (sizes.featuredTile + 16) > 3)
        }
    }

    /// 再生画面を左右 2 列にするのは、横長で、2 列が入る幅のあるときだけ
    @Test func playerUsesTwoColumnsOnlyInWideLandscape() {
        func columns(_ width: CGFloat, _ height: CGFloat) -> Bool {
            LayoutSizes(size: CGSize(width: width, height: height)).playerHasTwoColumns
        }
        #expect(columns(1133, 744))     // iPad mini の横
        #expect(columns(1376, 1032))    // 13 インチの横
        #expect(!columns(744, 1133))    // iPad の縦
        #expect(!columns(1032, 1376))
        #expect(!columns(700, 600))     // 横長でも、2 列には狭い
        #expect(!columns(440, 956))     // iPhone
        #expect(!columns(0, 0))
    }

    /// 画面写真（1080×810pt）と同じ寸法になること
    @Test func playerMatchesAppleMusicOnIPad() {
        let landscape = LayoutSizes(size: CGSize(width: 1080, height: 810))
        #expect(landscape.playerMargin == 52)
        #expect(landscape.playerColumn == 406)
        // 右の列に、大きな歌詞が 1 行 10 文字ほど入る幅が残る
        #expect(1080 - landscape.playerMargin * 3 - landscape.playerColumn > 32 * landscape.lyricScale * 10)
        #expect(LayoutSizes(size: CGSize(width: 834, height: 1210)).playerMargin == 78)
        #expect(LayoutSizes.compact.playerMargin == 26)
        #expect(LayoutSizes.compact.lyricScale == 1)
    }

    /// いまの行を置く高さ。iPad の横向きの Apple Music は、折り返した行もまとまりの真ん中をジャケットの中心にそろえる。
    /// ほかは行の上端をそろえる
    @Test func activeLyricIsPlacedLikeAppleMusic() {
        let landscape = LayoutSizes(size: CGSize(width: 1080, height: 810))
        let oneRow = landscape.lyricTop(lineHeight: 50, viewport: 740)
        let twoRows = landscape.lyricTop(lineHeight: 125, viewport: 740)
        #expect(oneRow + 25 == twoRows + 62.5)
        // とても長い行でも、上へはみ出さない
        #expect(landscape.lyricTop(lineHeight: 900, viewport: 740) == 0)

        for sizes in [LayoutSizes(size: CGSize(width: 810, height: 1080)), .compact] {
            #expect(sizes.lyricTop(lineHeight: 50, viewport: 600) == sizes.lyricTop(lineHeight: 125, viewport: 600))
        }
        #expect(LayoutSizes.compact.lyricTop(lineHeight: 50, viewport: 600) == 48)
    }

    /// 音量の輪は、横長の画面でもはみ出さない。iPhone では今までどおり幅の 8 割
    @Test func volumeKnobFitsTheScreen() {
        #expect(VolumeHUDModel.knobDiameter(in: CGSize(width: 390, height: 844)) == 390 * 0.8)
        #expect(VolumeHUDModel.knobDiameter(in: CGSize(width: 440, height: 956)) == 440 * 0.8)
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 834, height: 1210), CGSize(width: 1000, height: 400)] {
            let diameter = VolumeHUDModel.knobDiameter(in: size)
            #expect(diameter <= 400)
            #expect(diameter <= min(size.width, size.height) * 0.8)
        }
    }
}
