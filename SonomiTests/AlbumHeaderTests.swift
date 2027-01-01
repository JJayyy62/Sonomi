import SwiftUI
import Testing
@testable import Sonomi

/// アルバムの画面のヘッダー。アーティスト名は、押せる範囲を広げても、ただの文字と同じ高さに並べる
/// （2 行になったときに、題名やその下の情報と重なっていた）
@MainActor
struct AlbumHeaderTests {
    private func header(_ artist: String, opens: Bool) -> some View {
        AlbumHeader(artworkURL: nil, title: "Blue - Single", subtitle: artist,
                    artist: opens ? .artist(ofAlbum: "1", by: artist, service: .appleMusic) : nil,
                    detail: "Apple Music · オルタナティブ · 2026年", badges: [.lossless], play: {}, shuffle: {})
            .environment(AppNavigator())
    }

    private func height(_ artist: String, opens: Bool, size: DynamicTypeSize = .large) -> CGFloat {
        let view = header(artist, opens: opens).dynamicTypeSize(size)
        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 330, height: 5000)).height
    }

    /// 押せるときと、ただの文字のときの高さの差。重なれば負になる
    private func extra(_ artist: String, size: DynamicTypeSize = .large) -> CGFloat {
        height(artist, opens: true, size: size) - height(artist, opens: false, size: size)
    }

    private let long = "MILLENNIUM PARADE, Saya Gray, Daniel Caesar & 常田大希"

    @Test func aTwoLineArtistNameKeepsItsHeight() {
        #expect(height(long, opens: false) > height("yonige", opens: false) + 15)
        #expect((0...3).contains(extra(long)))
    }

    @Test func aOneLineArtistNameKeepsItsHeight() {
        #expect((0...3).contains(extra("yonige")))
    }

    @Test func largeTextKeepsItsHeight() {
        #expect((0...3).contains(extra("yonige", size: .accessibility3)))
    }
}
