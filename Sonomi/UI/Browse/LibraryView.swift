import SwiftUI

struct LibraryView: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify

    var body: some View {
        List {
            Section {
                LibraryLink("Sonosお気に入り", symbol: "star", route: .browse(title: "Sonosお気に入り", id: "FV:2"))
                LibraryLink("Sonosプレイリスト", symbol: "music.note.list", route: .browse(title: "Sonosプレイリスト", id: "SQ:"))
            }
            if !music.isAuthorized {
                Section {
                    LibraryLink("Apple Musicと連携", symbol: "link", route: .connectServices)
                } footer: {
                    Text("連携すると、自分のプレイリストとアルバムが表示されます。")
                }
            } else if music.apiAvailable != false {
                // Apple Music API が使えないときは、開いても空になる行は出さない
                Section {
                    // 中身は Apple Music のものだけなので、ほかのサービスと共通の欄に見えないよう、この枠の中に置く
                    LibraryLink("最近追加した項目", symbol: "clock", route: .libraryRecent)
                    LibraryLink("プレイリスト", symbol: "music.note.list", route: .libraryPlaylists)
                    LibraryLink("アーティスト", symbol: "music.mic", route: .libraryArtists)
                    LibraryLink("アルバム", symbol: "square.stack", route: .libraryAlbums)
                    LibraryLink("曲", symbol: "music.note", route: .librarySongs)
                } header: {
                    ServiceTag(service: .appleMusic, size: 11)
                } footer: {
                    if let problem = music.libraryProblem { Text(problem) }
                }
            }
            if spotify.isConnected {
                Section {
                    LibraryLink("プレイリスト", symbol: "music.note.list", route: .spotifyPlaylists)
                    LibraryLink("アルバム", symbol: "square.stack", route: .spotifyAlbums)
                } header: {
                    ServiceTag(service: .spotify, size: 11)
                } footer: {
                    if let problem = spotify.libraryProblem { Text(problem) }
                }
            }
            Section {
                LibraryLink("ミュージックライブラリ", symbol: "externaldrive", route: .musicLibrary)
            } footer: {
                Text("Sonosに登録した、NASや共有フォルダの音楽です。")
            }
        }
        .inkBackground(grouped: true)
        .navigationTitle("ライブラリ")
    }
}

/// Sonos に登録したミュージックライブラリ（NAS・共有フォルダ）の入り口
struct MusicLibraryView: View {
    @Environment(\.layoutSizes) private var sizes

    var body: some View {
        List {
            link("アーティスト", symbol: "music.mic", id: "A:ALBUMARTIST")
            link("アルバム", symbol: "square.stack", id: "A:ALBUM")
            link("曲", symbol: "music.note", id: "A:TRACKS")
            link("ジャンル", symbol: "guitars", id: "A:GENRE")
            link("読み込んだプレイリスト", symbol: "list.bullet.rectangle", id: "A:PLAYLISTS")
        }
        .inkBackground(grouped: true)
        .navigationTitle("ミュージックライブラリ")
        .toolbarTitleDisplayMode(sizes.isWide ? .inlineLarge : .inline)
    }

    private func link(_ title: String, symbol: String, id: String) -> some View {
        LibraryLink(title, symbol: symbol, route: .browse(title: title, id: id))
    }
}

/// ライブラリの行。アイコンは色を付けず、並びを静かに見せる
private struct LibraryLink: View {
    let title: String
    let symbol: String
    let route: AppRoute

    init(_ title: String, symbol: String, route: AppRoute) {
        self.title = title
        self.symbol = symbol
        self.route = route
    }

    var body: some View {
        NavigationLink(value: route) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(.white)
            }
            .padding(.vertical, 6)
        }
    }
}

/// Sonos の ContentDirectory を汎用的にブラウズする画面
struct BrowseView: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.layoutSizes) private var sizes
    let title: String
    let objectID: String
    var container: DIDLItem?

    @State private var items: [DIDLItem] = []
    @State private var loading = true
    @State private var failed = false

    private var tracks: [DIDLItem] { items.filter { !$0.isContainer } }
    private var albumArtwork: URL? {
        container?.artworkURL(host: store.artworkHost) ?? tracks.first?.artworkURL(host: store.artworkHost)
    }
    private var showsAlbumHeader: Bool { container?.isAlbumLike == true && !tracks.isEmpty }

    var body: some View {
        // Group だと、行と格子が切り替わったときに下の .task がもう一度走る
        ZStack {
            if sizes.isWide, Self.showsCovers(items, in: objectID) { grid } else { list }
        }
        .navigationTitle(showsAlbumHeader ? "" : title)
        .toolbarTitleDisplayMode(showsAlbumHeader ? .inline : sizes.isWide ? .inlineLarge : .large)
        .overlay {
            if loading {
                ProgressView()
            } else if failed {
                // 読み込む先は Sonos のスピーカーなので、インターネットではなくスピーカーとの接続を案内する
                LoadFailedView(title: "読み込めませんでした", message: "スピーカーが同じWi-Fiにあるか確かめてください。") {
                    Task { await load() }
                }
            } else if items.isEmpty {
                ContentUnavailableView("項目がありません", systemImage: "music.note.list")
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: store.sonosPlaylistsRevision) { _, _ in
            if objectID == "SQ:" { Task { await load() } }
        }
    }

    /// 広い画面で、行ではなくジャケットを並べて見せる一覧か（お気に入りと、アルバムやプレイリストだけの一覧）
    static func showsCovers(_ items: [DIDLItem], in objectID: String) -> Bool {
        guard !items.isEmpty else { return false }
        return objectID == "FV:2" || items.allSatisfy { $0.isBrowsable && $0.isAlbumLike }
    }

    private var grid: some View {
        CoverGrid {
            ForEach(items) { item in
                if item.isFavorite {
                    FavoriteTile(favorite: item, fillsColumn: true)
                } else {
                    BrowseTile(item: item).contextMenu { menu(for: item) }
                }
            }
        }
    }

    private var list: some View {
        List {
            if showsAlbumHeader, let container {
                Section {
                    AlbumHeader(
                        artworkURL: albumArtwork,
                        title: container.title,
                        subtitle: container.artist ?? tracks.first?.artist,
                        detail: "\(tracks.count)曲",
                        badges: [],
                        play: { if let first = tracks.first { store.play(first, in: container, index: 0, shuffle: false) } },
                        shuffle: { if let first = tracks.first { store.play(first, in: container, index: 0, shuffle: true) } })
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if item.isBrowsable {
                        NavigationLink(value: AppRoute.browse(title: item.title, id: item.id, container: item)) {
                            TrackRow(title: item.title, subtitle: item.artist, artworkURL: item.artworkURL(host: store.artworkHost))
                        }
                        .contextMenu { menu(for: item) }
                    } else {
                        Button {
                            let trackIndex = tracks.firstIndex(of: item) ?? 0
                            store.play(item, in: container?.resURI != nil ? container : nil, index: trackIndex)
                        } label: {
                            SonosItemRow(item: item, number: showsAlbumHeader ? (item.trackNumber ?? index + 1) : nil)
                        }
                        .buttonStyle(.plain)
                        .rowMenu(showsButton: sizes.isWide || showsAlbumHeader) { menu(for: item) }
                        .checksLibraryState(of: CatalogTrack(item)?.content)
                        .modifier(AlbumRowIfNeeded(isAlbum: showsAlbumHeader))
                        .swipeActions(edge: .leading) {
                            Button { store.enqueue(item, mode: .next) } label: {
                                Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
                            }
                            .tint(.indigo)
                        }
                        .swipeActions(edge: .trailing) {
                            Button { store.enqueue(item, mode: .end) } label: {
                                Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .inkBackground(artwork: showsAlbumHeader ? albumArtwork : nil)
    }

    @ViewBuilder
    private func menu(for item: DIDLItem) -> some View {
        let track = CatalogTrack(item)
        LibraryMenuItems(content: track?.content)
        Section {
            Button("再生", systemImage: "play.fill") { store.play(item) }
            if let uri = item.resURI, !SonosStore.isStreamURI(uri) {
                Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(item, mode: .next) }
                Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(item, mode: .end) }
            }
        }
        PageMenuItems(track: track, current: container?.upnpClass.contains("album") == true ? .album : nil)
    }

    private func load() async {
        loading = items.isEmpty
        failed = false
        var collected: [DIDLItem] = []
        var start = 0
        do {
            repeat {
                let result = try await store.browse(objectID, start: start, count: 200)
                collected += result.items
                start += result.items.count
                if result.items.isEmpty || start >= result.total { break }
            } while start < 2000
            items = collected
        } catch {
            failed = items.isEmpty
        }
        loading = false
    }
}

/// Sonos の一覧の曲。見えている行だけカタログで調べ、日本語表記と E マークを出す
private struct SonosItemRow: View {
    @Environment(SonosStore.self) private var store
    let item: DIDLItem
    /// アルバムの中の曲順。nil ならジャケットを出す
    let number: Int?
    @State private var details: SonosItemDetails?

    var body: some View {
        TrackRow(title: details?.names?.title ?? item.title,
                 subtitle: number != nil ? nil
                    : [details?.names?.artist ?? item.artist, item.serviceDescription].compactMap { $0 }.joined(separator: " · "),
                 artworkURL: number != nil ? nil : item.artworkURL(host: store.artworkHost) ?? details?.artworkURL,
                 leadingNumber: number,
                 trailing: item.durationSeconds.map(TimeFormat.display),
                 explicit: details?.explicit == true)
            .task(id: item.resURI) { details = await SonosItemDetails.find(for: item) }
    }
}

/// 上にジャケットのある一覧の曲だけ、アルバムの曲の行にする
private struct AlbumRowIfNeeded: ViewModifier {
    let isAlbum: Bool

    func body(content: Content) -> some View {
        if isAlbum { content.trackListRow(numbered: true) } else { content }
    }
}

/// アルバム／プレイリストのヘッダー
struct AlbumHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutSizes) private var sizes
    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    let artworkURL: URL?
    /// `artworkURL` を読めないときに、代わりに使う画像（`CoverArtwork`）
    var fallbackCovers: [URL] = []
    let title: String
    let subtitle: String?
    /// アーティスト名（`subtitle`）を押すと開くページ。nil なら押せない
    var artist: AppRoute?
    let detail: String?
    let badges: [AudioQuality.Badge]
    /// 解説文。iPhone ではボタンの下に 2 行、iPad ではボタンの上に 3 行まで出す
    var notes: String?
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        if sizes.isWide, !typeSize.isAccessibilitySize { wide } else { stacked }
    }

    private var cover: some View {
        CoverArtwork(url: artworkURL, fallbacks: fallbackCovers, cornerRadius: 10, seed: title)
    }

    /// iPad の広い画面。iPad の Apple Music と同じく、左にジャケット、右に題名とボタンを置き、ボタンの下端をジャケットにそろえる
    private var wide: some View {
        HStack(spacing: 34) {
            cover
                .frame(width: sizes.headerArtwork, height: sizes.headerArtwork)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text(title)
                    .font(.title2.bold())
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    if let artist, let navigator {
                        Button { navigator.open(artist) } label: {
                            Text(subtitle).font(.title3).lineLimit(2).contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityHint("アーティストへ移動します")
                    } else {
                        Text(subtitle).font(.title3).lineLimit(2)
                    }
                }
                info
                .padding(.top, 4)
                Spacer(minLength: 0)
                if let notes {
                    NotesPreview(title: title, subtitle: subtitle, notes: notes, lines: 3).padding(.bottom, 16)
                }
                buttons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: sizes.headerArtwork)
        .padding(.bottom, 34)
    }

    /// iPhone。Apple Music（画面写真、2026-12-29）と同じく、ジャケットの下の中央に題名とボタンを置く
    private var stacked: some View {
        VStack(spacing: 2) {
            cover
                .frame(width: sizes.headerArtwork, height: sizes.headerArtwork)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                .padding(.bottom, 20)
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                let name = Text(subtitle).font(.title3)
                if let artist, let navigator {
                    // リスト全体の行が押せるようにならないよう、リンクではなくボタンにする
                    Button { navigator.open(artist) } label: {
                        // 押せる範囲を上下に広げ（1 行で高さ 44）、広げた分は下で打ち消す。
                        // 高さを決め打ちにすると、2 行のときに打ち消しすぎて、上下の文字と重なる
                        name.padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .padding(.vertical, -9)
                    .accessibilityHint("アーティストへ移動します")
                } else {
                    name
                }
            }
            // 1 行に収まらないときは、音質を下の行に送る
            ViewThatFits(in: .horizontal) {
                info
                VStack(spacing: 2) { infoItems }.modifier(InfoStyle())
            }
            buttons.padding(.top, 14)
            if let notes {
                NotesPreview(title: title, subtitle: subtitle, notes: notes, lines: 2).padding(.top, 14)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    private var info: some View {
        HStack(spacing: 6) { infoItems }.modifier(InfoStyle())
    }

    @ViewBuilder
    private var infoItems: some View {
        if let detail { Text(detail) }
        ForEach(badges, id: \.self) { Label(Self.label(for: $0), systemImage: $0.symbol) }
    }

    private struct InfoStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var buttons: some View {
        HStack(spacing: 14) {
            Button(action: shuffle) {
                Image(systemName: "shuffle")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .glass(in: Circle())
            }
            .accessibilityLabel("シャッフル")
            Button(action: play) {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill").accessibilityHidden(true)
                    Text("再生")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 16)
                .frame(minWidth: 160, minHeight: 48)
                .glassCapsule(Theme.accent)
            }
        }
        .buttonStyle(.plain)
    }

    static func label(for badge: AudioQuality.Badge) -> String {
        switch badge {
        case .dolbyAtmos: return "Dolby Atmos"
        case .hiResLossless: return "Hi-Res Lossless"
        case .lossless: return "Lossless"
        case .dolbyAudio: return "Dolby Audio"
        case .surround: return "サラウンド"
        }
    }
}
