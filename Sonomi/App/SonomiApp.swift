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
            switch phase {
            case .active: store.resume()
            case .background: store.suspend()
            default: break
            }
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
    }
}
