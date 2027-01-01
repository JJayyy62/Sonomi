import SwiftUI

// 音楽サービスの自分のライブラリの一覧。並べ方とメニューは Apple Music（iPhone の画面録画、2027-01-01）に合わせる

/// 一覧の枠。読み込み、検索、並べ替えを受け持ち、並べ終えたものを `content` に渡す
private struct LibraryList<Value: LibraryListable & Hashable & Sendable, Content: View>: View {
    private struct Input: Equatable { var entries: [LibraryEntry<Value>]; var order: LibraryOrder }

    @Environment(\.layoutSizes) private var sizes
    let title: String
    let service: StreamingService
    let entries: [LibraryEntry<Value>]
    /// 選べる順。最初のものが初めの順で、1 つだけならメニューを出さない
    let orders: [LibraryOrder]
    @AppStorage private var savedOrder: String
    /// 読み込めなかった理由
    let problem: String?
    let load: () async -> Void
    @ViewBuilder let content: ([LibraryEntry<Value>]) -> Content

    @State private var sorted: [LibraryEntry<Value>] = []
    @State private var loading = true
    @State private var attempt = 0
    @State private var query = ""

    /// - Parameter key: 選んだ順を覚えておく名前
    init(title: String, service: StreamingService, key: String, entries: [LibraryEntry<Value>], orders: [LibraryOrder],
         problem: String?, load: @escaping () async -> Void,
         @ViewBuilder content: @escaping ([LibraryEntry<Value>]) -> Content) {
        self.title = title
        self.service = service
        self.problem = problem
        self.load = load
        self.entries = entries
        self.orders = orders
        self.content = content
        _savedOrder = AppStorage(wrappedValue: orders[0].rawValue, "libraryOrder.\(key)")
    }

    private var order: LibraryOrder {
        LibraryOrder(rawValue: savedOrder).flatMap { orders.contains($0) ? $0 : nil } ?? orders[0]
    }

    var body: some View {
        let shown = sorted.matching(query)
        content(shown)
            .overlay { status(shown) }
            .navigationTitle(title)
            // 格子の一覧でも、引っ張らずに見えるようにする
            .searchable(text: $query, placement: sizes.isWide ? .automatic : .navigationBarDrawer(displayMode: .always), prompt: "\(title)を検索")
            .toolbar {
                if orders.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("並べ替え", selection: Binding(get: { order }, set: { savedOrder = $0.rawValue })) {
                                ForEach(orders, id: \.self) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("並べ替え", systemImage: "line.3.horizontal.decrease")
                        }
                        .tint(.white)
                    }
                }
            }
            .task(id: attempt) {
                loading = true
                await load()
                if !Task.isCancelled { loading = false }
            }
            .refreshable { await load() }
            .task(id: Input(entries: entries, order: order)) {
                let result = await Self.arrange(entries, by: order)
                if !Task.isCancelled { sorted = result }
            }
    }

    /// 曲が多いと読みを調べるのに時間がかかるので、画面を止めずに並べる
    private static func arrange(_ entries: [LibraryEntry<Value>], by order: LibraryOrder) async -> [LibraryEntry<Value>] {
        await Task.detached(priority: .userInitiated) { order.sort(entries) }.value
    }

    @ViewBuilder
    private func status(_ shown: [LibraryEntry<Value>]) -> some View {
        if !shown.isEmpty {
            EmptyView()
        } else if !entries.isEmpty, !sorted.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if loading || !entries.isEmpty {
            ProgressView()
        } else if let problem {
            LoadFailedView(title: "読み込めませんでした", message: problem) { attempt += 1 }
        } else {
            ContentUnavailableView("項目がありません", systemImage: "music.note.list",
                                   description: Text("\(service.displayName)のライブラリに項目がないか、まだ同期されていません。"))
        }
    }
}

extension LibraryList {
    /// Apple Music のライブラリの一覧
    init(title: String, kind: AppleMusicService.LibraryKind, music: AppleMusicService, entries: [LibraryEntry<Value>],
         orders: [LibraryOrder], @ViewBuilder content: @escaping ([LibraryEntry<Value>]) -> Content) {
        self.init(title: title, service: .appleMusic, key: "\(kind)", entries: entries, orders: orders,
                  problem: music.apiProblem ?? music.libraryProblem, load: { await music.loadLibrary(kind) }, content: content)
    }
}

/// Apple Music のプレイリスト／アルバムの一覧
struct LibraryCollectionsView: View {
    enum Kind { case playlists, albums }

    @Environment(AppleMusicService.self) private var music
    let kind: Kind

    var body: some View {
        switch kind {
        case .playlists:
            LibraryList(title: "プレイリスト", kind: .playlists, music: music, entries: music.library.playlists,
                        orders: [.dateAdded, .title]) { LibraryCollections(entries: $0, prefersRows: true) }
        case .albums:
            LibraryList(title: "アルバム", kind: .albums, music: music, entries: music.library.albums,
                        orders: [.artist, .title, .dateAdded, .year]) { LibraryCollections(entries: $0) }
        }
    }
}

/// Spotify のプレイリスト／保存したアルバムの一覧
struct SpotifyLibraryView: View {
    @Environment(SpotifyService.self) private var spotify
    let kind: SpotifyService.LibraryKind

    var body: some View {
        switch kind {
        case .playlists:
            // Spotify は、プレイリストを追加した日を返さない
            list("Spotifyプレイリスト", entries: spotify.playlists, orders: [.title]) { LibraryCollections(entries: $0, prefersRows: true) }
        case .albums:
            list("Spotifyアルバム", entries: spotify.albums, orders: [.artist, .title, .dateAdded, .year]) { LibraryCollections(entries: $0) }
        }
    }

    private func list(_ title: String, entries: [LibraryEntry<CatalogCollection>], orders: [LibraryOrder],
                      @ViewBuilder content: @escaping ([LibraryEntry<CatalogCollection>]) -> LibraryCollections) -> some View {
        LibraryList(title: title, service: .spotify, key: "spotify.\(kind)", entries: entries, orders: orders,
                    problem: spotify.libraryProblem, load: { await spotify.loadLibrary(kind) }, content: content)
    }
}

/// アルバム・プレイリストの並び。ジャケットを並べるか、行にする
private struct LibraryCollections: View {
    @Environment(\.layoutSizes) private var sizes
    let entries: [LibraryEntry<CatalogCollection>]
    /// iPhone では行にする
    var prefersRows = false

    var body: some View {
        if prefersRows, !sizes.isWide { rows } else { covers }
    }

    private var covers: some View {
        CoverGrid { ForEach(entries) { CatalogTile(collection: $0.value, fillsColumn: true) } }
            .environment(\.layoutSizes, sizes.artistShelf)
    }

    private var rows: some View {
        List(entries) { entry in
            NavigationLink(value: AppRoute.collection(entry.value)) {
                TrackRow(title: entry.value.title, artworkURL: entry.value.artworkURL)
            }
            .catalogMenu(entry.value.content)
            .listRowSeparator(entry.id == entries.first?.id ? .hidden : .automatic, edges: .top)
        }
        .listStyle(.plain)
        .inkBackground()
    }
}

/// 曲の一覧
struct LibrarySongsView: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(SonosStore.self) private var store

    var body: some View {
        LibraryList(title: "曲", kind: .songs, music: music, entries: music.library.songs, orders: [.title, .artist, .album]) { entries in
            List(entries) { entry in
                let track = entry.value
                Button { store.play(track.content) } label: {
                    TrackRow(title: track.title,
                             subtitle: [track.artist, track.album].compactMap { $0?.nilIfEmpty }.joined(separator: " · "),
                             artworkURL: track.artworkURL, explicit: track.explicit, dense: true)
                }
                .buttonStyle(.plain)
                .trackRowMenu(track)
                .trackListRow(numbered: false)
                .listRowSeparator(entry.id == entries.first?.id ? .hidden : .automatic, edges: .top)
            }
            .listStyle(.plain)
            .inkBackground()
        }
    }
}

// MARK: - アーティスト

struct LibraryArtistsView: View {
    @Environment(AppleMusicService.self) private var music

    var body: some View {
        LibraryList(title: "アーティスト", kind: .artists, music: music, entries: music.library.artists, orders: [.title]) { entries in
            List(entries) { entry in
                NavigationLink(value: AppRoute.libraryArtist(entry)) {
                    HStack(spacing: 12) {
                        LibraryArtistPhoto(artist: entry.value, size: 48)
                        Text(entry.value.name).lineLimit(2)
                    }
                }
                .listRowSeparator(entry.id == entries.first?.id ? .hidden : .automatic, edges: .top)
            }
            .listStyle(.plain)
            .inkBackground()
        }
    }
}

/// 一覧の返事に写真があればそれを使い、1 人ずつ調べ直さない
private struct LibraryArtistPhoto: View {
    let artist: CatalogArtist
    let size: CGFloat

    var body: some View {
        if artist.artworkURL == nil, !artist.serviceID.isEmpty {
            ArtistPhoto(artist: artist, size: size)
        } else {
            ArtworkView(url: artist.artworkURL, cornerRadius: size / 2, placeholderSymbol: "music.mic", seed: artist.name)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// ライブラリのアーティスト 1 人。ライブラリにあるアルバムだけを並べる
struct LibraryArtistView: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(SonosStore.self) private var store
    @Environment(\.layoutSizes) private var sizes
    let artist: LibraryEntry<CatalogArtist>

    @State private var albums: [LibraryEntry<CatalogCollection>] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 14) {
                    LibraryArtistPhoto(artist: artist.value, size: sizes.isWide ? sizes.artistPhoto : 120)
                    name
                }
                .frame(maxWidth: .infinity)
                if !albums.isEmpty {
                    HStack(spacing: 14) {
                        playButton("再生", "play.fill", shuffle: false)
                        playButton("シャッフル", "shuffle", shuffle: true)
                    }
                    .frame(maxWidth: 420)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: shelf.coverSpacing, alignment: .top), count: sizes.coverColumns),
                          spacing: 18) {
                    ForEach(albums) { album in
                        NavigationLink(value: AppRoute.collection(album.value)) {
                            CoverLabel(title: album.value.title, subtitle: album.value.releaseDate?.releaseYearText,
                                       artworkURL: album.value.artworkURL)
                        }
                        .buttonStyle(PressableStyle())
                        .catalogMenu(album.value.content)
                    }
                }
                .environment(\.layoutSizes, shelf)
                status
            }
            .padding(.horizontal, sizes.pageMargin)
            .padding(.vertical, 12)
        }
        .background(Theme.ink.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            guard phase != .loaded else { return }
            phase = .loading
            do {
                albums = try await music.albums(ofLibraryArtist: artist.id)
                    .sorted { CatalogCollection.newestFirst($0.value, $1.value) }
                phase = .loaded
            } catch {
                phase.fail(error)
            }
        }
    }

    private var shelf: LayoutSizes { sizes.artistShelf }

    /// 押すとカタログのアーティストのページへ。カタログにいなければ、ただの名前にする
    @ViewBuilder
    private var name: some View {
        let text = Text(artist.value.name).font(.title.bold()).multilineTextAlignment(.center)
        if artist.value.serviceID.isEmpty {
            text.accessibilityAddTraits(.isHeader)
        } else {
            NavigationLink(value: AppRoute.catalogArtist(artist.value)) {
                HStack(spacing: 6) {
                    text
                    Image(systemName: "chevron.forward")
                        .font(.headline)
                        .foregroundStyle(Theme.playerSecondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("アーティストのページを開きます")
        }
    }

    private func playButton(_ title: String, _ symbol: String, shuffle: Bool) -> some View {
        Button { store.play(albums.map(\.value.content), shuffle: shuffle) } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(shuffle ? .white : Theme.onAccent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .glassCapsule(shuffle ? nil : Theme.accent)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var status: some View {
        switch phase {
        case .loading:
            ProgressView().padding(.vertical, 32)
        case .failed(let failure):
            LoadFailedView(title: "アルバムを読み込めませんでした", message: failure.message) { attempt += 1 }
        case .loaded:
            if albums.isEmpty {
                Text("ライブラリにアルバムがありません").foregroundStyle(Theme.textSecondary).padding(.vertical, 32)
            }
        }
    }
}

// MARK: - 最近追加した項目

private let recentLimit = 100

/// 最近追加したアルバムとプレイリスト（ライブラリの Apple Music の枠と、iPad のサイドバーから開く）
struct LibraryRecentView: View {
    @Environment(AppleMusicService.self) private var music
    @Environment(\.layoutSizes) private var sizes
    @State private var loading = true

    var body: some View {
        let recent = music.library.recent(limit: recentLimit)
        CoverGrid { ForEach(recent) { CatalogTile(collection: $0.value, fillsColumn: true) } }
            .environment(\.layoutSizes, sizes.artistShelf)
            .navigationTitle("最近追加した項目")
            .overlay {
                if !recent.isEmpty {
                    EmptyView()
                } else if loading {
                    ProgressView()
                } else if let problem = music.apiProblem ?? music.libraryProblem {
                    LoadFailedView(title: "読み込めませんでした", message: problem) { Task { await load() } }
                } else {
                    ContentUnavailableView("項目がありません", systemImage: "music.note.list",
                                           description: Text("Apple Musicのライブラリに項目がないか、まだ同期されていません。"))
                }
            }
            .task { await load() }
            .refreshable { await music.loadRecentlyAdded() }
    }

    private func load() async {
        loading = true
        await music.loadRecentlyAdded()
        loading = false
    }
}
