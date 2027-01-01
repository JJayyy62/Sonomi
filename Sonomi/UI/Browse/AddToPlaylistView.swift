import SwiftUI

/// プレイリストに足すもの
struct PlaylistAddition: Identifiable, Hashable {
    let content: ServiceContent
    var id: ServiceContent { content }

    /// 足せるもの。自分のライブラリにだけあるアルバムとプレイリストも、カタログにある曲は足せる
    static func canAdd(_ content: ServiceContent) -> Bool {
        content.service == .appleMusic && (content.kind != .track || CatalogItem(content) != nil)
    }

    /// 足す曲の ID。カタログにない曲は足せないので、その数も返す
    @MainActor
    func songs() async throws -> (ids: [String], skipped: Int) {
        if content.kind == .track { return ([content.id], 0) }
        let tracks = try await content.service.adapter.tracks(of: CatalogCollection(
            service: content.service, kind: content.kind, serviceID: content.id, title: content.title, subtitle: ""))
        let ids = tracks.map(\.serviceID).filter { !$0.isEmpty }
        return (ids, tracks.count - ids.count)
    }

    static func doneMessage(playlist: String, skipped: Int) -> String {
        "「\(playlist)」に追加しました" + (skipped > 0 ? "（Apple Musicにない\(skipped)曲を除く）" : "")
    }
}

/// 曲を足すプレイリストを選ぶシート
struct AddToPlaylistView: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let addition: PlaylistAddition

    @State private var playlists: [CatalogCollection] = []
    @State private var phase = LoadPhase.loading
    @State private var attempt = 0
    @State private var query = ""
    /// 足している途中（二重に足さないよう、その間は押せなくする）
    @State private var adding = false
    @State private var naming = false
    @State private var name = ""

    private var shown: [CatalogCollection] {
        let term = query.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? playlists : playlists.filter { $0.title.localizedStandardContains(term) }
    }

    var body: some View {
        NavigationStack {
            List(shown) { playlist in
                Button {
                    add(to: playlist.title) { try await AppleMusicLibrary.shared.add(songIDs: $0, toPlaylist: playlist.serviceID) }
                } label: {
                    TrackRow(title: playlist.title, artworkURL: playlist.artworkURL)
                }
                .buttonStyle(.plain)
                .listRowSeparator(playlist.id == shown.first?.id ? .hidden : .automatic, edges: .top)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .disabled(adding)
            .overlay { status }
            .sheetBackground()
            .navigationTitle("プレイリストに追加")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "プレイリストで検索")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }.tint(.white)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("新規プレイリスト", systemImage: "plus") {
                        name = ""
                        naming = true
                    }
                    .tint(.white)
                    .disabled(adding)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
            }
        }
        .alert("新規プレイリスト", isPresented: $naming) {
            TextField("プレイリスト名", text: $name)
            Button("キャンセル", role: .cancel) {}
            Button("作成") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                add(to: name) { try await AppleMusicLibrary.shared.createPlaylist(named: name, songIDs: $0) }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Apple Musicのライブラリに作り、選んだ曲を入れます。")
        }
        .task(id: attempt) {
            phase = .loading
            do {
                playlists = try await AppleMusicLibrary.shared.editablePlaylists()
                phase = .loaded
            } catch {
                phase.fail(error)
            }
        }
        .sonosToast()
    }

    @ViewBuilder
    private var status: some View {
        if adding || phase == .loading {
            ProgressView()
        } else if case .failed(let failure) = phase {
            LoadFailedView(title: "プレイリストを読み込めませんでした", message: failure.message) { attempt += 1 }
        } else if playlists.isEmpty {
            ContentUnavailableView("プレイリストがありません", systemImage: "music.note.list",
                                   description: Text("左下の「＋」で作れます。"))
        } else if shown.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }

    private func add(to playlist: String, _ write: @escaping @MainActor ([String]) async throws -> Void) {
        guard !adding else { return }
        adding = true
        Task {
            defer { adding = false }
            do {
                let songs = try await addition.songs()
                guard !songs.ids.isEmpty else {
                    store.show(message: "Apple Musicにある曲がないので、追加できません")
                    return
                }
                try await write(songs.ids)
                dismiss()
                store.show(message: PlaylistAddition.doneMessage(playlist: playlist, skipped: songs.skipped),
                           symbol: "checkmark.circle.fill")
            } catch {
                store.show(message: LibraryActions.message(for: error))
            }
        }
    }
}
