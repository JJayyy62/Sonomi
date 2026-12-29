import Foundation
import Testing
@testable import Sonomi

struct ArtistPhotoTests {
    /// 横長の画像の指定を、正方形の切り抜きに変える
    @Test func usesASquareCropOfThePageImage() {
        let html = #"<meta property="og:image" content="https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/a/b_cropped.png/1200x630cw.png">"#
        #expect(AppleMusicPage.squareArtwork(in: html)?.absoluteString
                == "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/a/b_cropped.png/600x600cc.jpg")
        #expect(AppleMusicPage.squareArtwork(in: "<html></html>") == nil)
    }

    /// iPhone のアーティストの画面は写真を画面の幅いっぱいに出すので、大きい画像に差し替える
    @Test func asksAppleForALargerPhoto() {
        let photo = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/b_cropped.png/600x600cc.jpg")
        #expect(photo?.appleArtwork(side: 1200).absoluteString
                == "https://is1-ssl.mzstatic.com/image/thumb/a/b_cropped.png/1200x1200cc.jpg")
        // Apple の画像サーバーでなければ、そのまま
        let other = URL(string: "https://i.scdn.co/image/600x600cc.jpg")
        #expect(other?.appleArtwork(side: 1200) == other)
    }

    @Test func showsReleaseDatesInJapanese() {
        #expect("2026-10-08".releaseDateText == "2026年10月8日")
        #expect("2026".releaseDateText == "2026年")
        #expect("2026-10-08".releaseYearText == "2026年")
        #expect("".releaseYearText == nil)
    }
}
