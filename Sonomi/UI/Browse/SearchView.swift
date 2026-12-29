import MusicKit
import SwiftUI

struct SearchView: View {
    enum Scope: String, CaseIterable, Identifiable {
        case appleMusic, spotify, library
        var id: String { rawValue }

        var service: StreamingService? { StreamingService(rawValue: rawValue) }
        var title: String { service?.displayName ?? "ライブラリ" }
        var tint: Color { service?.tint ?? Theme.textSecondary }
    }

    @Environment(SonosStore.self) private var store
    @Environment(AppleMusicService.self) private var music
    @Environment(SpotifyService.self) private var spotify
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.layoutSizes) private var sizes
    @State private var query = ""
    @State private var history = SearchHistory()
    @AppStorage("searchScope") private var scope: Scope = .appleMusic
    @State private var results = AppleMusicSearchResults()
    @State private var spotifyResults = CatalogSearchResults()
    /// MusicKit が使えないときの Apple Music 検索結果（公開検索API）
    @State private var appleFallbackResults = CatalogSearchResults()
    @State private var searchError: String?
    @State private var showLink = false
    @State private var libraryResults: [LibrarySection] = []

    struct LibrarySection: Identifiable {
        let title: String
        let items: [DIDLItem]
        var id: String { title }
    }
    @State private var searching = false
    /// 最後まで探し終えた検索（入力の途中で「見つかりません」を出さないため）
    @State private var finishedSearch: String?
    private var searchKey: String { "\(scope.rawValue)|\(query)" }

    var body: some View {
        List {
            ChipBar(items: Scope.allCases.map { .init(value: $0, title: $0.title, tint: $0.tint) }, selection: $scope)
                // 一覧の余白（`InkListBackground`）の分を戻し、チップを画面の端まで流せるようにする
                .listRowInsets(EdgeInsets(top: 4, leading: 20 - sizes.pageMargin, bottom: 8, trailing: 20 - sizes.pageMargin))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            switch scope {
            case .appleMusic: appleMusicResults
            case .spotify: spotifyResultList
            case .library: libraryResultList
            }

            if showsHistory { historyList }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .inkBackground()
        .navigationTitle("検索")
        // 検索欄はいつも見えるよう、見出しの下に固定する
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Self.prompt(for: scope))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("リンクから再生", systemImage: "link") { showLink = true }
                    .tint(.white)
            }
        }
        .sheet(isPresented: $showLink) {
            LinkPlaySheet(preferred: scope.service).presentationDetents([.medium, .large])
        }
        .overlay {
            if searching {
                ProgressView()
            } else if showsStart {
                startView
            } else if finishedSearch == searchKey, hasNoResults {
                ContentUnavailableView.search(text: query.trimmingCharacters(in: .whitespaces))
            }
        }
        .task(id: searchKey) {
            let key = searchKey
            let term = query.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty else {
                results = AppleMusicSearchResults()
                spotifyResults = CatalogSearchResults()
                appleFallbackResults = CatalogSearchResults()
                searchError = nil
                libraryResults = []
                return
            }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searching = true
            defer {
                searching = false
                if !Task.isCancelled { finishedSearch = key }
            }
            switch scope {
            case .appleMusic:
                searchError = nil
                if !music.usesFallbackSearch {
                    do {
                        let found = try await music.search(term)
                        if !Task.isCancelled {
                            results = found
                            appleFallbackResults = CatalogSearchResults()
                        }
                        return
                    } catch {
                        // 開発者トークンが取れないなどで MusicKit が使えない → 公開検索APIで探す
                    }
                }
                do {
                    let found = try await ITunesCatalog.search(term)
                    if !Task.isCancelled {
                        results = AppleMusicSearchResults()
                        appleFallbackResults = found
                    }
                } catch {
                    if !Task.isCancelled { searchError = "Apple Musicを検索できませんでした（\(error.localizedDescription)）" }
                }
            case .spotify:
                guard spotify.isConnected else { return }
                searchError = nil
                do {
                    let found = try await spotify.search(term)
                    if !Task.isCancelled { spotifyResults = found }
                } catch {
                    // 通信の失敗を「見つかりません」と取り違えないよう、画面にも出す
                    if !Task.isCancelled {
                        spotifyResults = CatalogSearchResults()
                        searchError = "Spotifyを検索できませんでした（\(error.localizedDescription)）"
                    }
                }
            case .library:
                await searchLibrary(term)
            }
        }
    }

    // MARK: History

    /// 検索欄が空のときに出す。Spotify につないでいないときは、つなぐカードだけを出す
    private var showsHistory: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty
            && !history.items.isEmpty
            && (scope != .spotify || spotify.isConnected)
    }

    /// 検索欄も履歴も空のとき
    private var showsStart: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty
            && history.items.isEmpty
            && (scope != .spotify || spotify.isConnected)
    }

    private var startView: some View {
        ContentUnavailableView {
            Label("音楽を探す", systemImage: "magnifyingglass")
        } description: {
            Text(scope == .library
                 ? "Sonosに登録したミュージックライブラリから、曲・アルバム・アーティストを探せます。"
                 : "曲・アルバム・アーティストを探せます。共有リンクを貼り付けて再生することもできます。")
        } actions: {
            if scope != .library {
                Button { showLink = true } label: {
                    Text("リンクから再生").foregroundStyle(.white)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
        }
    }

    private var hasNoResults: Bool {
        switch scope {
        case .appleMusic:
            return searchError == nil && appleFallbackResults.isEmpty && results.songs.isEmpty && results.albums.isEmpty
                && results.playlists.isEmpty && results.artists.isEmpty
        case .spotify: return spotify.isConnected && searchError == nil && spotifyResults.isEmpty
        case .library: return libraryResults.isEmpty
        }
    }

    private var historyList: some View {
        Section {
            ForEach(history.items) { item in
                Group {
                    switch item {
                    case .song(let track): songButton(track)
                    case .artist(let artist): artistButton(artist)
                    case .album(let album): collectionLink(album)
                    case .library(let item): libraryRow(item)
                    }
                }
                .swipeActions {
                    Button("削除", systemImage: "trash", role: .destructive) { history.remove(item) }
                        .tint(.red)
                }
            }
        } header: {
            HStack {
                Text("最近検索した項目")
                Spacer()
                Button("消去") { withAnimation { history.clear() } }
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                    .accessibilityLabel("最近検索した項目をすべて消去")
            }
            // 広い画面では、見出しの右端も行とそろえる
            .listRowInsets(.horizontal, sizes.isWide ? 20 : nil)
        }
    }

    private func songButton(_ track: CatalogTrack) -> some View {
        CatalogTrackButton(track: track) { history.add(.song(track)) }
    }

    private func artistButton(_ artist: CatalogArtist) -> some View {
        openButton(.catalogArtist(artist), remember: .artist(artist)) {
            ArtistPhoto(artist: artist, size: 48)
            Text(artist.name)
        }
    }

    /// 開いたことを履歴に残すリンク。`NavigationLink` はタップを知らせてくれないので、同じ見た目のボタンにする
    private func openButton(_ route: AppRoute, remember item: SearchHistory.Item,
                            @ViewBuilder label: () -> some View) -> some View {
        Button {
            // 開く途中でもう一度押されても、2 枚積まない
            guard navigator.paths[.search]?.isEmpty ?? true else { return }
            history.add(item)
            navigator.open(route)
        } label: {
            HStack(spacing: 12) {
                label()
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func prompt(for scope: Scope) -> String {
        switch scope {
        case .library: return "ライブラリのアーティスト、曲、アルバム"
        default: return "\(scope.title)のアーティスト、曲、アルバムなど"
        }
    }

    // MARK: Spotify

    @ViewBuilder
    private var spotifyResultList: some View {
        if !spotify.isConnected {
            ServiceConnectCard(service: .spotify)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else {
            searchErrorRow
            catalogResultList(spotifyResults)
        }
    }

    /// Spotify と Apple Music（公開検索API）の共通の結果表示
    @ViewBuilder
    private func catalogResultList(_ found: CatalogSearchResults) -> some View {
        if !found.tracks.isEmpty {
            Section("曲") {
                ForEach(found.tracks) { track in songButton(track) }
            }
        }
        if !found.albums.isEmpty {
            Section("アルバム") {
                ForEach(found.albums) { album in collectionLink(album) }
            }
        }
        if !found.playlists.isEmpty {
            Section("プレイリスト") {
                ForEach(found.playlists) { playlist in collectionLink(playlist) }
            }
        }
        if !found.artists.isEmpty {
            Section("アーティスト") {
                ForEach(found.artists) { artist in
                    artistButton(artist)
                }
            }
        }
    }

    @ViewBuilder
    private func collectionLink(_ collection: CatalogCollection) -> some View {
        let row = TrackRow(title: collection.title, subtitle: collection.subtitle, artworkURL: collection.artworkURL)
        if collection.kind == .album {
            openButton(.collection(collection), remember: .album(collection)) { row }
                .contextMenu { EnqueueMenu(content: collection.content) { history.add(.album(collection)) } }
        } else {
            NavigationLink(value: AppRoute.collection(collection)) { row }
                .contextMenu { EnqueueMenu(content: collection.content) }
        }
    }

    // MARK: Apple Music

    @ViewBuilder
    private var searchErrorRow: some View {
        if let searchError {
            Label(searchError, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var appleMusicResults: some View {
        searchErrorRow
        if music.usesFallbackSearch || !appleFallbackResults.isEmpty {
            if !query.isEmpty, !appleFallbackResults.isEmpty {
                Text("プレイリストは検索できません。理由は 設定 > 音楽サービス > Apple Music で確認できます。")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            catalogResultList(appleFallbackResults)
        } else {
            if !results.songs.isEmpty {
                Section("曲") {
                    ForEach(results.songs) { song in
                        SongRow(song: song) { history.add(.song(CatalogTrack(song))) }
                    }
                }
            }
            if !results.albums.isEmpty {
                Section("アルバム") {
                    ForEach(results.albums) { album in
                        openButton(.appleAlbum(album), remember: .album(CatalogCollection(album))) {
                            TrackRow(title: album.title, subtitle: album.artistName,
                                     artworkURL: album.artwork?.url(width: 120, height: 120))
                        }
                    }
                }
            }
            if !results.playlists.isEmpty {
                Section("プレイリスト") {
                    ForEach(results.playlists) { playlist in
                        NavigationLink(value: AppRoute.applePlaylist(playlist)) {
                            TrackRow(title: playlist.name, subtitle: playlist.curatorName,
                                     artworkURL: playlist.artwork?.url(width: 120, height: 120))
                        }
                    }
                }
            }
            if !results.artists.isEmpty {
                Section("アーティスト") {
                    ForEach(results.artists) { artist in
                        openButton(.appleArtist(artist), remember: .artist(CatalogArtist(artist))) {
                            ArtworkView(url: artist.artwork?.url(width: 120, height: 120), cornerRadius: 24, placeholderSymbol: "music.mic", seed: artist.name)
                                .frame(width: 48, height: 48)
                            Text(artist.name)
                        }
                    }
                }
            }
        }
    }

    // MARK: Library

    @ViewBuilder
    private var libraryResultList: some View {
        ForEach(libraryResults) { section in
            Section(section.title) {
                ForEach(section.items) { item in libraryRow(item) }
            }
        }
    }

    @ViewBuilder
    private func libraryRow(_ item: DIDLItem) -> some View {
        if item.isBrowsable {
            openButton(.browse(title: item.title, id: item.id, container: item), remember: .library(item)) {
                TrackRow(title: item.title, subtitle: item.artist, artworkURL: item.artworkURL(host: store.artworkHost))
            }
        } else {
            Button {
                history.add(.library(item))
                store.play(item)
            } label: {
                TrackRow(title: item.title, subtitle: [item.artist, item.album].compactMap { $0 }.joined(separator: " · "),
                         artworkURL: item.artworkURL(host: store.artworkHost))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(item, mode: .next) }
                Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(item, mode: .end) }
                AlbumMenuItem(track: CatalogTrack(item))
            }
        }
    }

    private func searchLibrary(_ term: String) async {
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? term
        // 3 つの問い合わせは関係しないので同時に送り（1 つずつ待つと 3 回分待つ）、並びはこれまでどおりにする
        async let artists = try? store.browse("A:ALBUMARTIST:\(encoded)", count: 30)
        async let albums = try? store.browse("A:ALBUM:\(encoded)", count: 30)
        async let tracks = try? store.browse("A:TRACKS:\(encoded)", count: 30)
        let found = [("アーティスト", await artists), ("アルバム", await albums), ("曲", await tracks)]
        var sections: [LibrarySection] = []
        for (title, result) in found {
            if let result, !result.items.isEmpty {
                sections.append(LibrarySection(title: title, items: result.items))
            }
        }
        guard !Task.isCancelled else { return }
        libraryResults = sections
    }
}

struct SongRow: View {
    @Environment(SonosStore.self) private var store
    let song: Song
    /// タップして再生したときに呼ぶ（検索の履歴に残すため）
    var onPlay: () -> Void = {}

    var body: some View {
        Button {
            onPlay()
            store.playAppleMusic(.song(id: song.id.rawValue, title: song.title))
        } label: {
            TrackRow(title: song.title,
                     subtitle: [song.artistName, song.albumTitle].compactMap { $0 }.joined(separator: " · "),
                     artworkURL: song.artwork?.url(width: 120, height: 120))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                store.enqueueAppleMusic(.song(id: song.id.rawValue, title: song.title), mode: .next)
            }
            Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") {
                store.enqueueAppleMusic(.song(id: song.id.rawValue, title: song.title), mode: .end)
            }
            AlbumMenuItem(track: .appleMusic(id: song.id.rawValue, title: song.title, artist: song.artistName,
                                             album: song.albumTitle, duration: song.duration))
        }
    }
}

extension CatalogTrack {
    init(_ song: Song) {
        self = .appleMusic(id: song.id.rawValue, title: song.title, artist: song.artistName,
                           album: song.albumTitle, duration: song.duration)
        artworkURL = song.artwork?.url(width: 200, height: 200)
        explicit = song.contentRating == .explicit
        releaseDate = song.releaseDate?.formatted(.iso8601.year().month().day())
    }
}

extension CatalogCollection {
    init(_ album: Album) {
        self.init(service: .appleMusic, kind: .album, serviceID: album.id.rawValue, title: album.title,
                  subtitle: album.artistName, artworkURL: album.artwork?.url(width: 500, height: 500),
                  detail: album.releaseDate.map { "\(Calendar.current.component(.year, from: $0))年" },
                  releaseDate: album.releaseDate.map { $0.formatted(.iso8601.year().month().day()) },
                  trackCount: album.trackCount)
    }
}

extension CatalogArtist {
    init(_ artist: Artist) {
        self.init(service: .appleMusic, serviceID: artist.id.rawValue, name: artist.name,
                  artworkURL: artist.artwork?.url(width: 500, height: 500))
    }
}
