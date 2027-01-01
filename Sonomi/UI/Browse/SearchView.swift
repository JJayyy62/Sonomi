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
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var history = SearchHistory()
    @AppStorage("searchScope") private var scope: Scope = .appleMusic
    @State private var hits = SearchHits()
    /// 結果をどの種類に絞るか
    @State private var filter: SearchHits.Kind = .top
    @State private var searchError: LoadFailure?
    /// 「もう一度試す」を押すたびに増える
    @State private var attempt = 0
    @State private var showLink = false
    @State private var searching = false
    /// 最後まで探し終えた検索（入力の途中で「見つかりません」を出さないため）
    @State private var finishedSearch: String?
    private var searchKey: String { "\(scope.rawValue)|\(query)|\(unconnected == nil)" }
    /// 探すのに連携やログインがいるのに、まだしていないサービス
    private var unconnected: StreamingService? {
        switch scope {
        case .appleMusic: music.isAuthorized ? nil : .appleMusic
        case .spotify: spotify.isConnected ? nil : .spotify
        case .library: nil
        }
    }

    var body: some View {
        List {
            ChipBar(items: Scope.allCases.map { .init(value: $0, title: $0.title, tint: $0.tint) }, selection: $scope)
                // 一覧の余白（`InkListBackground`）の分を戻し、チップを画面の端まで流せるようにする
                .listRowInsets(EdgeInsets(top: 4, leading: 20 - sizes.pageMargin, bottom: 8, trailing: 20 - sizes.pageMargin))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if let service = unconnected {
                ServiceConnectCard(service: service)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if !term.isEmpty {
                FilterBar(kinds: SearchHits.Kind.filters(for: scope.service), selection: $filter)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20 - sizes.pageMargin, bottom: 6, trailing: 20 - sizes.pageMargin))
                    .listRowSeparator(.hidden, edges: .top)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in sizes.pageMargin }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    .listRowBackground(Color.clear)
                searchErrorRow
                ForEach(hits.list(filter)) { hitRow($0) }
            }

            if showsHistory { historyList }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .inkBackground()
        .navigationTitle("検索")
        // 検索欄はいつも見えるよう、見出しの下に固定する
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Self.prompt(for: scope))
        .searchFocused($searchFocused)
        .task(id: navigator.wantsSearchFocus) {
            guard navigator.wantsSearchFocus else { return }
            // タブが切り替わって検索欄が出るまで待つ。出る前に指定しても効かない
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            searchFocused = true
            navigator.wantsSearchFocus = false
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("リンクから再生", systemImage: "link") { showLink = true }
                    .tint(.white)
            }
        }
        .sheet(isPresented: $showLink) {
            LinkPlaySheet(preferred: scope.service).compactDetents([.medium, .large])
        }
        .overlay {
            if searching {
                ProgressView()
            } else if showsStart {
                startView
            } else if finishedSearch == searchKey, searchError == nil, hits.list(filter).isEmpty, unconnected == nil {
                if filter == .top || hits.isEmpty {
                    ContentUnavailableView.search(text: term)
                } else {
                    ContentUnavailableView("\(filter.title)は見つかりませんでした", systemImage: "magnifyingglass",
                                           description: Text("「\(term)」のほかの検索結果はあります。"))
                }
            }
        }
        // 前の検索対象の結果を、別の検索対象のものとして見せない
        .onChange(of: scope) {
            hits = SearchHits()
            filter = .top
            searchError = nil
            finishedSearch = nil
        }
        .task(id: "\(searchKey)|\(attempt)") {
            let key = searchKey
            let term = term
            guard !term.isEmpty else {
                hits = SearchHits()
                filter = .top
                searchError = nil
                finishedSearch = nil
                return
            }
            // 結果から開いたページから戻ったときにも呼ばれる。同じ検索の結果があれば、そのまま見せる
            guard finishedSearch != key || searchError != nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            searchError = nil
            do {
                guard let found = try await search(term), !Task.isCancelled else { return }
                hits = found
                finishedSearch = key
            } catch {
                // 通信の失敗を「見つかりません」と取り違えないよう、画面に出す
                guard !Task.isCancelled else { return }
                hits = SearchHits()
                searchError = LoadFailure(error)
            }
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    private func search(_ term: String) async throws -> SearchHits? {
        switch scope {
        case .appleMusic:
            guard music.isAuthorized else { return nil }
            return try await music.search(term)
        case .spotify:
            guard spotify.isConnected else { return nil }
            return SearchHits(try await spotify.search(term), term: term)
        case .library:
            return await searchLibrary(term)
        }
    }

    // MARK: History

    /// 検索欄が空のときに出す。Spotify につないでいないときは、つなぐカードだけを出す
    private var showsHistory: Bool {
        term.isEmpty
            && !history.items.isEmpty
            && unconnected == nil
    }

    /// 検索欄も履歴も空のとき
    private var showsStart: Bool {
        term.isEmpty
            && history.items.isEmpty
            && unconnected == nil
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
    private func openButton(_ route: AppRoute, remember item: SearchHistory.Item?,
                            @ViewBuilder label: () -> some View) -> some View {
        Button {
            // 開く途中でもう一度押されても、2 枚積まない
            guard navigator.paths[.search]?.isEmpty ?? true else { return }
            if let item { history.add(item) }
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

    // MARK: Results

    @ViewBuilder
    private func hitRow(_ hit: SearchHit) -> some View {
        Group {
            switch hit.item {
            case .song(let track):
                let remember = { history.add(.song(track)) }
                Button {
                    remember()
                    store.play(track.content)
                } label: {
                    hitLabel(hit, subtitle: [track.artist, filter == .top ? nil : track.album], artworkURL: track.artworkURL,
                             explicit: track.explicit)
                }
                .buttonStyle(.plain)
                .trackRowMenu(track, onPlay: remember)
            case .artist(let artist, let route):
                openButton(route, remember: .artist(artist)) { hitLabel(hit, subtitle: [], artist: artist) }
            case .album(let album, let route):
                openButton(route, remember: .album(album)) {
                    hitLabel(hit, subtitle: [album.subtitle], artworkURL: album.artworkURL)
                }
                .catalogMenu(album.content) { history.add(.album(album)) }
            case .playlist(let playlist, let route):
                openButton(route, remember: nil) {
                    hitLabel(hit, subtitle: [playlist.subtitle], artworkURL: playlist.artworkURL)
                }
                .catalogMenu(playlist.content)
            case .library(let item, let kind):
                let artworkURL = item.artworkURL(host: store.artworkHost)
                if item.isBrowsable {
                    openButton(.browse(title: item.title, id: item.id, container: item), remember: .library(item)) {
                        hitLabel(hit, subtitle: [kind == .artists ? nil : item.artist], artworkURL: artworkURL)
                    }
                } else {
                    Button { playLibrary(item) } label: {
                        hitLabel(hit, subtitle: [item.artist, filter == .top ? nil : item.album], artworkURL: artworkURL)
                    }
                    .buttonStyle(.plain)
                    .rowMenu { libraryMenu(item) }
                }
            }
        }
        .frame(minHeight: 76)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 68 }
        // Apple Music と同じく、区切り線は画面の右端まで引く
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width + sizes.pageMargin }
    }

    /// Apple Music と同じく、「上位の検索結果」では種類を頭に付ける（「曲 · アーティスト名」）
    private func hitLabel(_ hit: SearchHit, subtitle: [String?], artworkURL: URL? = nil, artist: CatalogArtist? = nil,
                          explicit: Bool = false) -> some View {
        let parts = (filter == .top || subtitle.isEmpty ? [hit.kind.title] : []) + subtitle.compactMap { $0?.nilIfEmpty }
        return HStack(spacing: 12) {
            if let artist {
                ArtistPhoto(artist: artist, size: 56)
            } else {
                ArtworkView(url: artworkURL, cornerRadius: hit.kind == .artists ? 28 : 6, seed: hit.title)
                    .frame(width: 56, height: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(hit.title).font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    if explicit { ExplicitBadge() }
                }
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func collectionLink(_ collection: CatalogCollection) -> some View {
        let row = TrackRow(title: collection.title, subtitle: collection.subtitle, artworkURL: collection.artworkURL)
        if collection.kind == .album {
            openButton(.collection(collection), remember: .album(collection)) { row }
                .catalogMenu(collection.content) { history.add(.album(collection)) }
        } else {
            NavigationLink(value: AppRoute.collection(collection)) { row }
                .catalogMenu(collection.content)
        }
    }

    @ViewBuilder
    private var searchErrorRow: some View {
        if let searchError {
            LoadFailedView(title: "\(scope.title)を検索できませんでした", message: searchError.message) { attempt += 1 }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    // MARK: Library

    @ViewBuilder
    private func libraryRow(_ item: DIDLItem) -> some View {
        if item.isBrowsable {
            openButton(.browse(title: item.title, id: item.id, container: item), remember: .library(item)) {
                TrackRow(title: item.title, subtitle: item.artist, artworkURL: item.artworkURL(host: store.artworkHost))
            }
        } else {
            Button { playLibrary(item) } label: {
                TrackRow(title: item.title, subtitle: [item.artist, item.album].compactMap { $0 }.joined(separator: " · "),
                         artworkURL: item.artworkURL(host: store.artworkHost))
            }
            .buttonStyle(.plain)
            .contextMenu { libraryMenu(item) }
        }
    }

    private func playLibrary(_ item: DIDLItem) {
        history.add(.library(item))
        store.play(item)
    }

    @ViewBuilder
    private func libraryMenu(_ item: DIDLItem) -> some View {
        Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(item, mode: .next) }
        Button("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(item, mode: .end) }
        PageMenuItems(track: CatalogTrack(item))
    }

    private func searchLibrary(_ term: String) async -> SearchHits {
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? term
        // 3 つの問い合わせは関係しないので同時に送る（1 つずつ待つと 3 回分待つ）
        async let artists = try? store.browse("A:ALBUMARTIST:\(encoded)", count: 30)
        async let albums = try? store.browse("A:ALBUM:\(encoded)", count: 30)
        async let tracks = try? store.browse("A:TRACKS:\(encoded)", count: 30)
        func hits(_ items: [DIDLItem]?, _ kind: SearchHits.Kind) -> [SearchHit] {
            (items ?? []).map { SearchHit(item: .library($0, kind)) }
        }
        return SearchHits(songs: hits(await tracks?.items, .songs), artists: hits(await artists?.items, .artists),
                          albums: hits(await albums?.items, .albums), term: term)
    }
}

/// 検索結果の絞り込み。Apple Music と同じく、選んだものだけ色の付いた枠にする
private struct FilterBar: View {
    @Environment(\.layoutSizes) private var sizes
    let kinds: [SearchHits.Kind]
    @Binding var selection: SearchHits.Kind

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 1) {
                ForEach(kinds) { kind in
                    let selected = kind == selection
                    Button { selection = kind } label: {
                        Text(kind.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Theme.onAccent : .white)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 36)
                            .background(selected ? Theme.accent : .clear, in: Capsule())
                            // 見た目は 36pt のまま、押せる範囲を 44pt に広げる
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .animation(.smooth(duration: 0.25), value: selection)
            .padding(.horizontal, sizes.pageMargin)
        }
        .sensoryFeedback(.selection, trigger: selection)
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
                  trackCount: album.trackCount, artworkColor: album.artwork?.backgroundHex)
    }
}

extension CatalogCollection {
    init(_ playlist: Playlist) {
        self.init(service: .appleMusic, kind: .playlist, serviceID: playlist.id.rawValue, title: playlist.name,
                  subtitle: playlist.curatorName ?? "Apple Music", artworkURL: playlist.artwork?.url(width: 500, height: 500),
                  artworkColor: playlist.artwork?.backgroundHex)
    }
}

extension CatalogArtist {
    init(_ artist: Artist) {
        self.init(service: .appleMusic, serviceID: artist.id.rawValue, name: artist.name,
                  artworkURL: artist.artwork?.url(width: 500, height: 500), artworkColor: artist.artwork?.backgroundHex)
    }
}

private extension Artwork {
    /// 背景色を、Apple Music API の `bgColor` と同じ形（`1a2b3c`）にしたもの
    var backgroundHex: String? {
        guard let color = backgroundColor?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let parts = color.components, parts.count >= 3 else { return nil }
        return parts.prefix(3).map { String(format: "%02x", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }
}
