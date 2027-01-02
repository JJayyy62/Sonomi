import SwiftUI

struct RootView: View {
    enum Section: String, CaseIterable, Identifiable {
        case home, library, search
        /// ライブラリの中身。広い画面で、サイドバーの項目にする
        case favorites, sonosPlaylists, connect, appleRecent, applePlaylists, appleArtists, appleAlbums, appleSongs
        case spotifyPlaylists, spotifyAlbums, musicLibrary
        var id: String { rawValue }

        var title: String {
            switch self {
            case .home: return "ホーム"
            case .library: return "ライブラリ"
            case .search: return "検索"
            case .favorites: return "Sonosお気に入り"
            case .sonosPlaylists: return "Sonosプレイリスト"
            case .connect: return "Apple Musicと連携"
            case .applePlaylists: return "プレイリスト"
            case .appleRecent: return "最近追加した項目"
            case .appleArtists: return "アーティスト"
            case .appleAlbums: return "アルバム"
            case .appleSongs: return "曲"
            // サイドバーには Apple Music の項目も並ぶので、サービスの名前を付ける
            case .spotifyPlaylists: return "Spotifyプレイリスト"
            case .spotifyAlbums: return "Spotifyアルバム"
            case .musicLibrary: return "ミュージックライブラリ"
            }
        }

        var symbol: String {
            switch self {
            case .home: return "house.fill"
            case .library: return "square.stack.fill"
            case .search: return "magnifyingglass"
            case .favorites: return "star"
            case .sonosPlaylists, .applePlaylists, .spotifyPlaylists: return "music.note.list"
            case .connect: return "link"
            case .appleRecent: return "clock"
            case .appleArtists: return "music.mic"
            case .appleAlbums, .spotifyAlbums: return "square.stack"
            case .appleSongs: return "music.note"
            case .musicLibrary: return "externaldrive"
            }
        }

        /// ライブラリの項目を開いたときのページ。ライブラリの項目でなければ nil
        var route: AppRoute? {
            switch self {
            case .home, .library, .search: return nil
            case .favorites: return .browse(title: title, id: "FV:2")
            case .sonosPlaylists: return .browse(title: title, id: "SQ:")
            case .connect: return .connectServices
            case .applePlaylists: return .libraryPlaylists
            case .appleRecent: return .libraryRecent
            case .appleArtists: return .libraryArtists
            case .appleAlbums: return .libraryAlbums
            case .appleSongs: return .librarySongs
            case .spotifyPlaylists: return .spotifyPlaylists
            case .spotifyAlbums: return .spotifyAlbums
            case .musicLibrary: return .musicLibrary
            }
        }

        /// ライブラリに出す項目。Apple Music と Spotify は、つないでいて使えるときだけ
        static func library(authorized: Bool, apiAvailable: Bool?, spotify: Bool) -> [Section] {
            let apple: [Section] = !authorized ? [.connect] : apiAvailable == false ? []
                : [.appleRecent, .applePlaylists, .appleArtists, .appleAlbums, .appleSongs]
            return [.favorites, .sonosPlaylists] + apple + (spotify ? [.spotifyPlaylists, .spotifyAlbums] : []) + [.musicLibrary]
        }
    }

    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify
    @Environment(SonosStore.self) private var store
    @Bindable var navigator: AppNavigator
    @Namespace private var playerTransition
    @State private var layoutSizes = LayoutSizes.compact
    /// サイドバーを除いた、ページの範囲
    @State private var page = PageSpan()
    #if DEBUG
    @State private var lyricsPreview = LyricsPreviewRequest.fromLaunchArguments
    /// 開発用：起動引数 -SonomiLinkSheet <リンク> で「リンクから再生」をそのリンク入りで開く
    @State private var linkSheetText = UserDefaults.standard.string(forKey: "SonomiLinkSheet")
    #endif

    var body: some View {
        // Apple Music と同じく、標準のタブ（Liquid Glass）の上にミニプレイヤーを浮かべる。
        // 下へスクロールするとタブが縮み、ミニプレイヤーはその横に並ぶ
        TabView(selection: $navigator.section) {
            Tab(Section.home.title, systemImage: Section.home.symbol, value: Section.home) {
                stack(.home) { HomeView() }
            }
            if !layoutSizes.isWide {
                Tab(Section.library.title, systemImage: Section.library.symbol, value: Section.library) {
                    stack(.library) { LibraryView() }
                }
            }
            // 検索の役割を付けたタブ（システムが検索用の見た目・動きにする）
            Tab(Section.search.title, systemImage: Section.search.symbol, value: Section.search, role: .search) {
                stack(.search) { SearchView() }
            }
            // iPad の Apple Music と同じく、ライブラリの中身をサイドバーに並べる
            if layoutSizes.isWide {
                TabSection(Section.library.title) {
                    ForEach(Section.library(authorized: music.isAuthorized, apiAvailable: music.apiAvailable, spotify: spotify.isConnected)) { item in
                        Tab(item.title, systemImage: item.symbol, value: item) {
                            stack(item) { if let route = item.route { AppRouteView(route: route) } }
                        }
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(MiniPlayerPlacement(isWide: layoutSizes.isWide, leading: page.leading, transition: playerTransition,
                                      open: { navigator.showNowPlaying = true }) {
            WideMiniPlayer(panel: $navigator.panel) { navigator.showNowPlaying = true }
        })
        .sensoryFeedback(.selection, trigger: navigator.section)
        // メニューはどの画面からでも出せて、結果が届くころには閉じていることもあるので、ここでまとめて返す
        .sensoryFeedback(.success, trigger: store.queueAdditions)
        .sensoryFeedback(.success, trigger: AppleMusicLibrary.shared.additions)
        .task(id: music.isAuthorized) { await music.updateStorefront() }
        // 「Apple Musicと連携」の項目は、つなぐと消える
        .onChange(of: music.isAuthorized) { _, authorized in
            if authorized, navigator.section == .connect { navigator.section = .applePlaylists }
        }
        // Spotify の項目は、ログアウトすると消える
        .onChange(of: spotify.isConnected) { _, connected in
            if !connected, [.spotifyPlaylists, .spotifyAlbums].contains(navigator.section) { navigator.section = .favorites }
        }
        .background(Theme.ink.ignoresSafeArea())
        .fullScreenCover(isPresented: $navigator.showNowPlaying) {
            NowPlayingView(panel: $navigator.panel)
                .navigationTransition(.zoom(sourceID: "miniPlayer", in: playerTransition))
                // 下へスワイプして閉じている間、下げた画面の上に元の画面が見えるよう、覆いの背景は透明にする
                // （再生画面は自分の背景で全体を塗っている）
                .presentationBackground(.clear)
                .sheet(isPresented: settingsSheet(overPlayer: true)) { SettingsView() }
                .sheet(item: playlistSheet(overPlayer: true)) { AddToPlaylistView(addition: $0) }
        }
        .sheet(isPresented: settingsSheet(overPlayer: false)) { SettingsView() }
        .sheet(item: playlistSheet(overPlayer: false)) { AddToPlaylistView(addition: $0) }
        // 覆い（再生画面）にも、タブの中の画面にも渡す
        .environment(navigator)
        .environment(\.layoutSizes, layoutSizes)
        // キーボードが出ても縦長・横長の判断が変わらないよう、安全領域を除かない画面全体の大きさで決める
        .background {
            Color.clear
                .onGeometryChange(for: LayoutSizes.self) { LayoutSizes(size: $0.size) } action: {
                    navigator.adapt(isWide: $0.isWide)
                    layoutSizes = $0
                }
                .ignoresSafeArea()
        }
        #if DEBUG
        .fullScreenCover(item: $lyricsPreview) { LyricsPreviewView(request: $0).environment(\.layoutSizes, layoutSizes) }
        .sheet(isPresented: Binding(get: { linkSheetText != nil }, set: { if !$0 { linkSheetText = nil } })) {
            LinkPlaySheet(initialText: linkSheetText ?? "").presentationDetents([.large])
        }
        #endif
        // 追加の知らせは、Apple Music と同じくミニプレイヤーのすぐ上に出す
        .sonosToast(doneInset: layoutSizes.isWide ? 88 : 124)
        // ロック画面・ダイナミックアイランドの表示をタップして開かれたら再生画面を、共有メニューから開かれたらそのページを出す
        .onOpenURL { url in
            if url == NowPlayingLink.url {
                navigator.showNowPlaying = true
            } else if let route = OpenLink.route(for: url) {
                navigator.openLinked(route)
            } else if OpenLink.isOpenLink(url) {
                store.show(message: "このリンクはSonomiで開けません")
            }
        }
        // つまみ（2本指の回転）で音量を変えている間は、指の下のボタンが押されないようにする
        .disabled(KnobState.shared.isTurning)
        .background(RotationGestureInstaller())
        .task {
            #if DEBUG
            // 歌詞の確認画面では、スピーカーで再生中の曲の歌詞に置き換わらないよう、つながない
            if LyricsPreviewRequest.fromLaunchArguments != nil { return }
            #endif
            store.start()
        }
    }

    /// 設定のシート。再生画面が出ている間は、その上に出す
    private func settingsSheet(overPlayer: Bool) -> Binding<Bool> {
        Binding(get: { navigator.showSettings && navigator.showNowPlaying == overPlayer },
                set: { navigator.showSettings = $0 })
    }

    /// 「プレイリストに追加」のシート。再生画面が出ている間は、その上に出す
    private func playlistSheet(overPlayer: Bool) -> Binding<PlaylistAddition?> {
        Binding(get: { navigator.showNowPlaying == overPlayer ? navigator.playlistAddition : nil },
                set: { navigator.playlistAddition = $0 })
    }

    /// タブの中身。積む画面は `AppNavigator` が持ち、再生画面からもページを開ける
    private func stack(_ section: Section, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: navigator.path(for: section)) {
            root()
                .toolbarTitleDisplayMode(layoutSizes.isWide ? .inlineLarge : .automatic)
                .navigationDestination(for: AppRoute.self) { AppRouteView(route: $0) }
                .background(LargeTitleIndent(indent: layoutSizes.pageMargin - LayoutSizes.compact.pageMargin))
        }
        .environment(\.layoutSizes, layoutSizes.page(width: page.width))
        .background {
            Color.clear.onGeometryChange(for: PageSpan.self) { PageSpan($0.frame(in: .global)) } action: { frame in
                if section == navigator.section { page = frame }
            }
        }
    }
}

/// タブの上の欄（縮んだタブの横の欄）に置くミニプレイヤー。ガラスの枠は TabView が付ける
struct MiniPlayer: View {
    @Environment(SonosStore.self) private var store
    /// タブが縮んでその横に並んでいる（.inline）か、タブの上に広く出ている（.expanded）か
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let open: () -> Void

    /// 左右にスワイプしている量（曲の表示だけを指に合わせて少し動かす）
    @State private var dragOffset: CGFloat = 0
    @State private var skipCount = 0

    /// この距離を超えて離すと曲を切り替える
    private let skipThreshold: CGFloat = 50

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
            ArtworkView(url: store.displayArtworkURL, cornerRadius: 6, seed: store.track?.title)
                .frame(width: artworkSize, height: artworkSize)
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 0) {
                MarqueeText(store.displayTitle ?? "再生停止中", leadingBleed: 8, trailingBleed: 12)
                    .font(.footnote.weight(.semibold))
                HStack(spacing: 5) {
                    if let service = store.currentService, !store.isUnreachable {
                        Circle().fill(service.tint).frame(width: 5, height: 5)
                    }
                    MarqueeText(subtitle, leadingBleed: 4, trailingBleed: 12)
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            // 曲名とアーティスト名は、そろって流れ始める
            .marqueeGroup()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("再生画面を開きます")
            .accessibilityAction { open() }
            .offset(x: dragOffset)
            .opacity(1 - min(abs(dragOffset) / 160, 0.5))
            // 右の Spacer と幅を分け合わず、ボタンの手前まで文字を見せる
            .layoutPriority(1)
            Spacer(minLength: 4)
            // Apple Music と同じく、スキップを再生ボタンに寄せてカプセルの丸い端から離す
            HStack(spacing: 0) {
            Button { store.togglePlayPause() } label: {
                Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(store.isPlaying ? "一時停止" : "再生")
            // 縮んだタブの横に並んでいて狭いときは、Apple Music と同じく再生ボタンだけにする
            if placement != .inline {
                Button { store.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("次の曲")
            }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        // Apple Music と同じく、ジャケットをカプセルの丸い端から離して置く
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        // 欄の高さはシステムが決めていて伸びない。はみ出さない大きさで止める（標準のタブの文字と同じ考え方）
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        // 左にスワイプで次の曲、右にスワイプで前の曲（Apple Music のミニプレーヤーと同じ）
        .gesture(
            DragGesture(minimumDistance: 15)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height),
                          store.track != nil else { return }
                    // 指より少し遅れて動かし、引っぱっている感じを出す
                    dragOffset = value.translation.width * 0.45
                }
                .onEnded { value in
                    let width = value.translation.width
                    if store.track != nil, abs(width) > abs(value.translation.height),
                       abs(width) > skipThreshold || abs(value.predictedEndTranslation.width) > skipThreshold * 2 {
                        if width < 0 { store.next() } else { store.previousTrack() }
                        skipCount += 1
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { dragOffset = 0 }
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: skipCount)
    }

    private var artworkSize: CGFloat { placement == .inline ? 28 : 34 }

    private var subtitle: String {
        if store.isUnreachable { return "スピーカーが応答しません" }
        let room = store.selectedGroup?.name ?? "スピーカー未接続"
        guard let artist = store.displayArtist, !artist.isEmpty else { return room }
        return artist
    }
}

/// 大きな見出しの左端を、中身の余白（`LayoutSizes.pageMargin`）にそろえる。
/// 起動時の `UINavigationBar.appearance()` で決めると、iPad でウインドウの幅を変えても前の字下げが残る
private struct LargeTitleIndent: UIViewControllerRepresentable {
    let indent: CGFloat

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.indent = indent
        controller.apply()
    }

    final class Controller: UIViewController {
        var indent: CGFloat = 0

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = indent
            let current = bar.standardAppearance.largeTitleTextAttributes[.paragraphStyle] as? NSParagraphStyle
            guard (current?.firstLineHeadIndent ?? 0) != indent else { return }
            let appearance = UINavigationBarAppearance(barAppearance: bar.standardAppearance)
            appearance.largeTitleTextAttributes = bar.standardAppearance.largeTitleTextAttributes
            appearance.titleTextAttributes = bar.standardAppearance.titleTextAttributes
            appearance.largeTitleTextAttributes[.paragraphStyle] = style
            bar.standardAppearance = appearance
            bar.compactAppearance = appearance
            bar.scrollEdgeAppearance = appearance
        }
    }
}
