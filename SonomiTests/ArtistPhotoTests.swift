import Foundation
import Testing
@testable import Sonomi

struct ArtistPhotoTests {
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
