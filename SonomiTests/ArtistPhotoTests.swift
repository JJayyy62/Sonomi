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
}
