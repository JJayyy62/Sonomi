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
            #expect(sizes.featuredTile > sizes.tile)
            #expect(sizes.headerArtwork > LayoutSizes.compact.headerArtwork)
            // 棚には、次のカードがあると分かるよう、いつも 3 枚より多く見える
            #expect(width / (sizes.featuredTile + 16) > 3)
        }
    }

    /// iPad の Apple Music（画面写真、2026-12-28・29）と同じ、余白・間隔・列の数・カードの大きさになること
    @Test func coverGridMatchesAppleMusicOnIPad() {
        /// 1 列の幅
        func cover(_ sizes: LayoutSizes, _ width: CGFloat) -> CGFloat {
            (width - sizes.pageMargin * 2 + sizes.coverSpacing) / CGFloat(sizes.coverColumns) - sizes.coverSpacing
        }
        let landscape = LayoutSizes(size: CGSize(width: 1080, height: 810))
        #expect(landscape.coverColumns == 5)
        #expect(abs(cover(landscape, 1080) - 186.4) < 0.5)
        // 棚は、次のカードの端が見える大きさ
        #expect(landscape.tile == 182)
        #expect(landscape.featuredTile == 232)
        #expect(landscape.headerArtwork == 300)
        #expect(landscape.artistPhoto == 192)

        let portrait = LayoutSizes(size: CGSize(width: 810, height: 1080))
        #expect(portrait.coverColumns == 4)
        #expect(abs(cover(portrait, 810) - 173.4) < 0.5)

        // サイドバーを開いて、中身が 760pt になったとき。再生画面の大きさはウィンドウのまま
        let besideSidebar = landscape.page(width: 760)
        #expect(besideSidebar.coverColumns == 4)
        #expect(abs(cover(besideSidebar, 760) - 161) < 0.5)
        #expect(besideSidebar.playerHasTwoColumns)

        #expect(LayoutSizes.compact.page(width: 390) == .compact)
        #expect(LayoutSizes.compact.pageMargin == 20)
        #expect(LayoutSizes.compact.coverSpacing == 16)
    }

    /// アルバムやプレイリストだけの一覧とお気に入りは、広い画面ではジャケットを並べ、ほかは行のまま
    @Test func onlyCoverListsBecomeGrids() {
        let playlist = DIDLItem(id: "SQ:1", isContainer: true, upnpClass: "object.container.playlistContainer")
        let album = DIDLItem(id: "A:ALBUM/x", isContainer: true, upnpClass: "object.container.album.musicAlbum")
        let artist = DIDLItem(id: "A:ALBUMARTIST/x", isContainer: true, upnpClass: "object.container.person.musicArtist")
        let track = DIDLItem(id: "S://x", upnpClass: "object.item.audioItem.musicTrack")
        #expect(BrowseView.showsCovers([playlist, album], in: "SQ:"))
        #expect(!BrowseView.showsCovers([album, artist], in: "A:ALBUM"))
        #expect(!BrowseView.showsCovers([album, track], in: "A:ALBUM"))
        #expect(!BrowseView.showsCovers([], in: "SQ:"))
        // Sonos のお気に入りは、ホームの棚と同じカードで並べる
        #expect(BrowseView.showsCovers([track], in: "FV:2"))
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

    /// キーボードが出てページの高さが変わっても、別の値にしない（iPad で検索欄を押すと固まっていた）
    @Test func keyboardDoesNotChangeThePageSpan() {
        let normal = PageSpan(CGRect(x: 280, y: 32, width: 800, height: 758))
        #expect(PageSpan(CGRect(x: 280, y: 32, width: 800, height: 353)) == normal)
        #expect(PageSpan(CGRect(x: 0, y: 32, width: 1080, height: 758)) != normal)
    }

    @Test("部屋のボタンの名前は、中央のタブとぶつからない幅に収める")
    func roomNameFitsBesideTabs() {
        // iPad（第9世代）の縦は「Sonos Beam」（約 89pt）が入る
        #expect(LayoutSizes(size: CGSize(width: 810, height: 1080)).roomNameWidth >= 89)
        // 少し細くしたウインドウでは縮め、もっと細ければ記号だけにする
        #expect((60..<89).contains(LayoutSizes(size: CGSize(width: 770, height: 1000)).roomNameWidth))
        #expect(LayoutSizes(size: CGSize(width: 733, height: 1000)).roomNameWidth == 0)
        // iPhone と、サイドバーを開いている間は制限しない
        #expect(LayoutSizes.compact.roomNameWidth == .infinity)
        #expect(LayoutSizes(size: CGSize(width: 1080, height: 810)).page(width: 760).roomNameWidth == .infinity)
    }
}
