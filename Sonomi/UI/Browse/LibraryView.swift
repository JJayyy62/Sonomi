import SwiftUI

struct LibraryView: View {
    @Environment(AppleMusicService.self) private var music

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
                    LibraryLink("プレイリスト", symbol: "music.note.list", route: .libraryPlaylists)
                    LibraryLink("アルバム", symbol: "square.stack", route: .libraryAlbums)
                } header: {
                    ServiceTag(service: .appleMusic, size: 11)
                } footer: {
                    if let problem = music.libraryProblem { Text(problem) }
                }
            }
            Section {
                LibraryLink("ミュージックライブラリ", symbol: "externaldrive", route: .musicLibrary)
            } footer: {
                Text("Sonosに登録した、NASや共有フォルダの音楽です。")
            }
        }
        .inkBackground()
        .navigationTitle("ライブラリ")
    }
}

/// Sonos に登録したミュージックライブラリ（NAS・共有フォルダ）の入り口
struct MusicLibraryView: View {
    var body: some View {
        List {
            link("アーティスト", symbol: "music.mic", id: "A:ALBUMARTIST")
            link("アルバム", symbol: "square.stack", id: "A:ALBUM")
            link("曲", symbol: "music.note", id: "A:TRACKS")
            link("ジャンル", symbol: "guitars", id: "A:GENRE")
            link("読み込んだプレイリスト", symbol: "list.bullet.rectangle", id: "A:PLAYLISTS")
        }
        .inkBackground()
        .navigationTitle("ミュージックライブラリ")
        .navigationBarTitleDisplayMode(.inline)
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
    let title: String
    let objectID: String
    var container: DIDLItem?

    @State private var items: [DIDLItem] = []
    @State private var loading = true
    @State private var failed = false

    private var tracks: [DIDLItem] { items.filter { !$0.isContainer } }
    private var showsAlbumHeader: Bool { container?.isAlbumLike == true && !tracks.isEmpty }

    var body: some View {
        List {
            if showsAlbumHeader, let container {
                Section {
                    AlbumHeader(
                        artworkURL: container.artworkURL(host: store.artworkHost) ?? tracks.first?.artworkURL(host: store.artworkHost),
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
                            TrackRow(
                                title: item.title,
                                subtitle: showsAlbumHeader ? nil : [item.artist, item.serviceDescription].compactMap { $0 }.joined(separator: " · "),
                                artworkURL: showsAlbumHeader ? nil : item.artworkURL(host: store.artworkHost),
                                leadingNumber: showsAlbumHeader ? (item.trackNumber ?? index + 1) : nil,
                                trailing: item.durationSeconds.map(TimeFormat.display))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: item) }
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
        .inkBackground()
        .navigationTitle(showsAlbumHeader ? "" : title)
        .navigationBarTitleDisplayMode(showsAlbumHeader ? .inline : .large)
        .overlay {
            if loading {
                ProgressView()
            } else if failed {
                ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle")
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

    @ViewBuilder
    private func menu(for item: DIDLItem) -> some View {
        Button("再生", systemImage: "play.fill") { store.play(item) }
        if let uri = item.resURI, !SonosStore.isStreamURI(uri) {
            Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(item, mode: .next) }
            Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(item, mode: .end) }
        }
        // アルバムの画面では、もうそのアルバムを開いている
        if container?.upnpClass.contains("album") != true { AlbumMenuItem(track: CatalogTrack(item)) }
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

/// アルバム／プレイリストのヘッダー
struct AlbumHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutSizes) private var sizes
    @Environment(AppNavigator.self) private var navigator: AppNavigator?
    let artworkURL: URL?
    let title: String
    let subtitle: String?
    /// アーティスト名（`subtitle`）を押すと開くページ。nil なら押せない
    var artist: AppRoute?
    let detail: String?
    let badges: [AudioQuality.Badge]
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ArtworkView(url: artworkURL, cornerRadius: 24, seed: title)
                .frame(width: sizes.headerArtwork, height: sizes.headerArtwork)
                .shadow(color: .black.opacity(0.5), radius: 22, y: 12)
                .padding(.top, 8)
            Text(title)
                .font(.system(.title2, weight: .heavy))
                .multilineTextAlignment(.center)
            if let subtitle {
                let name = Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                if let artist, let navigator {
                    // リスト全体の行が押せるようにならないよう、リンクではなくボタンにする
                    Button { navigator.open(artist) } label: {
                        // 押せることが、色ではなく記号でも分かるようにする
                        HStack(spacing: 5) {
                            name
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .padding(.vertical, -8)
                    .accessibilityHint("アーティストへ移動します")
                } else {
                    name
                }
            }
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
            if !badges.isEmpty {
                HStack(spacing: 8) {
                    ForEach(badges, id: \.self) { badge in
                        Label(Self.label(for: badge), systemImage: badge.symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // 文字が大きいときは横に並べると切れるので、縦に並べる
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
            layout {
                PillButton(title: "再生", symbol: "play.fill", primary: true, action: play)
                PillButton(title: "シャッフル", symbol: "shuffle", action: shuffle)
            }
            // 広い画面で、ボタンが端から端まで伸びないようにする（iPhone の幅では、ここまで広がらない）
            .frame(maxWidth: LayoutSizes.buttonRowMaxWidth)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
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
