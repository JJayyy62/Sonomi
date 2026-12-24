import SwiftUI

struct LibraryView: View {
    @Environment(AppleMusicService.self) private var music

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let symbol: String
    }

    private let sonosEntries = [
        Entry(id: "FV:2", title: "Sonosお気に入り", symbol: "star"),
        Entry(id: "SQ:", title: "Sonosプレイリスト", symbol: "music.note.list"),
    ]

    private let libraryEntries = [
        Entry(id: "A:ALBUMARTIST", title: "アーティスト", symbol: "music.mic"),
        Entry(id: "A:ALBUM", title: "アルバム", symbol: "square.stack"),
        Entry(id: "A:TRACKS", title: "曲", symbol: "music.note"),
        Entry(id: "A:GENRE", title: "ジャンル", symbol: "guitars"),
        Entry(id: "A:PLAYLISTS", title: "読み込んだプレイリスト", symbol: "list.bullet.rectangle"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(sonosEntries) { entry in row(entry) }
            }
            // Apple Music API が使えないときは、開いても空になる行は出さない
            if music.apiAvailable != false {
                Section {
                    appleRow("プレイリスト", symbol: "music.note.list", route: .libraryPlaylists)
                    appleRow("アルバム", symbol: "square.stack", route: .libraryAlbums)
                } header: {
                    ServiceTag(service: .appleMusic, size: 11)
                } footer: {
                    if !music.isAuthorized {
                        Text("Apple Musicと連携すると、自分のライブラリのプレイリストとアルバムが表示されます。")
                    } else if let problem = music.libraryProblem {
                        Text(problem)
                    }
                }
            }
            Section {
                ForEach(libraryEntries) { entry in row(entry) }
            } header: {
                Text("ミュージックライブラリ（NAS・共有フォルダ）")
            } footer: {
                Text("Sonosに登録したローカルの音楽ライブラリです。Apple Musicなどのストリーミングは「検索」から探せます。自分のプレイリストは、純正のSonosアプリで「お気に入り」に追加すると「Sonosお気に入り」から再生できます。")
            }
        }
        .inkBackground()
        .navigationTitle("ライブラリ")
    }

    private func appleRow(_ title: String, symbol: String, route: AppRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StreamingService.appleMusic.tint)
                    .frame(width: 38, height: 38)
                    .background(StreamingService.appleMusic.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text(title).font(.body.weight(.semibold))
            }
            .padding(.vertical, 2)
        }
        .disabled(!music.isAuthorized)
    }

    private func row(_ entry: Entry) -> some View {
        NavigationLink(value: AppRoute.browse(title: entry.title, id: entry.id)) {
            HStack(spacing: 14) {
                Image(systemName: entry.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 38)
                    .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text(entry.title).font(.body.weight(.semibold))
            }
            .padding(.vertical, 2)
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
                .frame(width: 250, height: 250)
                .shadow(color: .black.opacity(0.5), radius: 22, y: 12)
                .padding(.top, 8)
            Text(title)
                .font(.system(.title2, weight: .heavy))
                .multilineTextAlignment(.center)
            if let subtitle {
                let name = Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(Color.appAccent)
                    .multilineTextAlignment(.center)
                if let artist, let navigator {
                    // リスト全体の行が押せるようにならないよう、リンクではなくボタンにする
                    Button { navigator.open(artist) } label: {
                        name.contentShape(Rectangle().inset(by: -8))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityHint("アーティストへ移動します")
                } else {
                    name
                }
            }
            if let detail {
                Text(detail.uppercased()).font(Theme.label(11)).tracking(1).foregroundStyle(Theme.textTertiary)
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
            HStack(spacing: 14) {
                PillButton(title: "再生", symbol: "play.fill", primary: true, action: play)
                PillButton(title: "シャッフル", symbol: "shuffle", action: shuffle)
            }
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
