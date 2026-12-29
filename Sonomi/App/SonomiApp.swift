import SwiftUI

@main
struct SonomiApp: App {
    @State private var store = SonosStore.shared
    @State private var music = AppleMusicService.shared
    @State private var spotify = SpotifyService.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Self.styleNavigationBar()
        LyricsService.removeLegacySourceSettings()
        // ロック画面のボタンでアプリが裏で起動されたときにも受け取れるよう、起動してすぐ用意する
        LockScreenPlayback.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(music)
                .environment(spotify)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            // 裏に回ったときに Sonos への問い合わせを止めるか、ロック画面のために続けるかは LockScreenPlayback が決める
            LockScreenPlayback.shared.scenePhaseChanged(phase)
        }
    }

    /// ナビゲーションバーの見出しを太字にする。
    /// 背景は塗らず、iOS 26 の Liquid Glass（スクロールした内容が上端でぼける効果）に任せる
    private static func styleNavigationBar() {
        func bold(_ style: UIFont.TextStyle) -> UIFont {
            UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: .bold)
        }
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.largeTitleTextAttributes = [.font: bold(.largeTitle), .foregroundColor: UIColor.white]
        appearance.titleTextAttributes = [.font: bold(.headline), .foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance

        // 広い画面では、大きな見出しの左端も中身の余白（`LayoutSizes.pageMargin`）にそろえる
        let wide = UINavigationBarAppearance(barAppearance: appearance)
        wide.largeTitleTextAttributes = appearance.largeTitleTextAttributes
        wide.titleTextAttributes = appearance.titleTextAttributes
        let indent = NSMutableParagraphStyle()
        indent.firstLineHeadIndent = LayoutSizes.widePageMargin - LayoutSizes.compact.pageMargin
        wide.largeTitleTextAttributes[.paragraphStyle] = indent
        let regular = UINavigationBar.appearance(for: UITraitCollection(horizontalSizeClass: .regular))
        regular.standardAppearance = wide
        regular.compactAppearance = wide
        regular.scrollEdgeAppearance = wide
    }
}
