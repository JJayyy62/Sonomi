import SwiftUI

struct QueuePanel: View {
    @Environment(SonosStore.self) private var store
    @Environment(\.layoutSizes) private var sizes
    @State private var showSave = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // iPad では、再生ボタンの両脇にある（`PlayModeButton`）
            if !sizes.isWide {
            HStack(spacing: 10) {
                ModeChip(title: "シャッフル", symbol: "shuffle", isOn: store.isShuffleOn,
                         spokenValue: store.isShuffleOn ? "オン" : "オフ") { store.toggleShuffle() }
                ModeChip(title: "リピート", symbol: store.playMode.repeatMode == .one ? "repeat.1" : "repeat",
                         isOn: store.playMode.repeatMode != .off, spokenValue: repeatValue) { store.cycleRepeat() }
            }
            }

            if let spotify = store.spotifyConnect {
                SpotifyUpNext(info: spotify)
            } else {
                sonosQueue
            }
        }
        .padding(.bottom, 8)
        .task { await store.refreshQueue() }
        .saveQueuePrompt(isPresented: $showSave)
    }

    private var repeatValue: String {
        switch store.playMode.repeatMode {
        case .off: return "オフ"
        case .all: return "すべて"
        case .one: return "1曲"
        }
    }

    @ViewBuilder
    private var sonosQueue: some View {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("次に再生").font(.headline)
                    if !store.isPlayingQueue, store.track != nil {
                        Text("キュー以外の音楽を再生中です")
                            .font(.caption)
                            .foregroundStyle(Theme.playerSecondary)
                    } else if !store.queue.isEmpty {
                        Text("長押しして並べ替え・左にスワイプして削除")
                            .font(.caption)
                            .foregroundStyle(Theme.playerSecondary)
                            // 読み上げでは、行のアクションで同じことができる
                            .accessibilityHidden(true)
                    }
                }
                Spacer()
                if store.canSaveQueue {
                    Button { showSave = true } label: {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 44, height: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("キューをプレイリストとして保存")
                }
            }

            if store.queue.isEmpty {
                ContentUnavailableView("キューは空です", systemImage: "list.bullet",
                                       description: Text("曲を長押しして「最後に追加」を選ぶと、ここに並びます。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(QueueEntry.entries(store.queue)) { entry in
                            let index = entry.index, item = entry.item
                            QueueRow(item: item,
                                     host: store.artworkHost,
                                     isCurrent: store.isPlayingQueue && index + 1 == store.currentTrackNumber,
                                     isPlaying: store.isPlaying,
                                     isPast: store.isPlayingQueue && index + 1 < store.currentTrackNumber)
                            .onTapGesture { store.playQueueItem(at: index) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(store.isPlayingQueue && index + 1 == store.currentTrackNumber
                                                    ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { store.playQueueItem(at: index) }
                            .accessibilityActions {
                                if let target = PlayerAccessibility.queueMove(index: index, up: true, count: store.queue.count) {
                                    Button("上へ移動") { store.moveQueueItem(from: [index], to: target) }
                                }
                                if let target = PlayerAccessibility.queueMove(index: index, up: false, count: store.queue.count) {
                                    Button("下へ移動") { store.moveQueueItem(from: [index], to: target) }
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: Self.trailingBleed))
                            .listRowSeparatorTint(.white.opacity(0.12))
                            // List を右へ広げた分、区切り線も行の中身の右端で止める
                            .alignmentGuide(.listRowSeparatorTrailing) { dimensions in dimensions.width }
                            // 削除は左スワイプだけ（編集モードの赤い削除ボタンは出さない）
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.removeQueueItems(at: IndexSet(integer: index))
                                } label: {
                                    Label("削除", systemImage: "trash")
                                        .labelStyle(.iconOnly)
                                }
                                .tint(.red)
                            }
                        }
                        // 編集モードにしなくても、長押ししてドラッグすれば並べ替えられる
                        .onMove { store.moveQueueItem(from: $0, to: $1) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    // 削除ボタンは List の右端を基準に置かれるので、List だけを右へ広げて行の中身は同じだけ内側に戻す。
                    // これで行の見た目は変わらず、削除ボタンの中心が上下の行の並べ替えつまみ（≡）の中心にそろう
                    .padding(.trailing, -Self.trailingBleed)
                    .onAppear { scrollToCurrent(proxy) }
                    .onChange(of: store.currentTrackNumber) { _, _ in
                        withAnimation { scrollToCurrent(proxy) }
                    }
                }
            }
    }

    /// List を右へ広げる幅。
    /// 削除ボタン（直径約 49pt の丸）は List の右端から約 10pt 内側に出る。この幅にすると、ボタンの中心が
    /// 上下の行の並べ替えつまみ（≡）の中心と 1pt 以内でそろう（iPhone 12 Pro のシミュレータで実測）
    private static let trailingBleed: CGFloat = 25.5

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        let index = store.currentTrackNumber - 1
        guard store.isPlayingQueue, store.queue.indices.contains(index) else { return }
        proxy.scrollTo(QueueEntry.entries(store.queue)[index].id, anchor: .top)
    }
}

/// キューの 1 行。Sonos の曲の ID（"Q:0/3"）は何番目かを表すだけで、並べ替えると別の曲の ID になる。
/// それを行の目印にすると、前の曲の日本語表記やジャケットが別の曲の行に残るので、曲の URI を目印にする
struct QueueEntry: Identifiable {
    let id: String
    let index: Int
    let item: DIDLItem

    static func entries(_ queue: [DIDLItem]) -> [QueueEntry] {
        var seen: [String: Int] = [:]
        return queue.enumerated().map { index, item in
            let uri = item.resURI ?? item.title
            let copy = seen[uri, default: 0]
            seen[uri] = copy + 1
            return QueueEntry(id: "\(uri)#\(copy)", index: index, item: item)
        }
    }
}

extension View {
    /// 名前を聞いて、キューを Sonos プレイリストとして保存する
    func saveQueuePrompt(isPresented: Binding<Bool>) -> some View {
        modifier(SaveQueuePrompt(isPresented: isPresented))
    }
}

private struct SaveQueuePrompt: ViewModifier {
    @Environment(SonosStore.self) private var store
    @Binding var isPresented: Bool
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("プレイリストとして保存", isPresented: $isPresented) {
                TextField("プレイリスト名", text: $name)
                Button("キャンセル", role: .cancel) {}
                Button("保存") { store.saveQueue(title: name) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("キューの\(store.queue.count)曲を、Sonosプレイリストに保存します。")
            }
            .onChange(of: isPresented) { _, shown in
                guard shown else { return }
                // 初めの名前は、キューを再生中なら今の曲、そうでなければキューの最初の曲から付ける
                let title = store.isPlayingQueue ? store.displayTitle : store.queue.first?.title
                name = title.map { store.queue.count > 1 ? "\($0) など" : $0 } ?? ""
            }
    }
}

/// Spotify Connect で再生中は、次の曲は Spotify が決める（Sonos のキューは使われない）
private struct SpotifyUpNext: View {
    let info: SonosStore.SpotifyConnectInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("次に再生").font(.headline)
                Text(info.singleTrack
                     ? "Spotifyで1曲だけ再生しているため、次からはSpotifyのおすすめ（自動再生）が流れます。続けて聴きたい場合は、アルバムやプレイリストのリンクから再生してください。"
                     : "Spotifyの「\(info.contextName ?? "アルバム")」を再生中です。次の曲はSpotifyが決めます。")
                    .font(.caption)
                    .foregroundStyle(Theme.playerSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let name = info.nextName {
                HStack(spacing: 12) {
                    ArtworkView(url: info.nextImageURL, cornerRadius: 8, seed: name)
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).lineLimit(1)
                        Text(info.nextArtist ?? "")
                            .font(.subheadline)
                            .foregroundStyle(Theme.playerSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .foregroundStyle(.white)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct QueueRow: View {
    let item: DIDLItem
    let host: String?
    let isCurrent: Bool
    let isPlaying: Bool
    let isPast: Bool

    /// 日本語表記（Sonos がローマ字で返す Apple Music の曲）。見えている行だけ調べる
    @State private var names: TrackNames?
    /// Apple のカタログで見つけた曲のアートワーク（再生画面と同じ画像を使うため）
    @State private var catalogArtwork: URL?
    /// Explicit（E マーク）の曲か（Apple のカタログで照合できた曲だけ分かる）
    @State private var explicit = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: catalogArtwork ?? item.artworkURL(host: host), cornerRadius: 8, seed: item.title)
                .frame(width: 46, height: 46)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.45))
                        PlayingBars(isAnimating: isPlaying, height: 16)
                            .foregroundStyle(.white)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(names?.title ?? item.title).lineLimit(1)
                    if explicit { ExplicitBadge(color: Theme.playerSecondary) }
                }
                Text(names?.artist ?? item.artist ?? "")
                    .font(.subheadline)
                    .foregroundStyle(Theme.playerSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let duration = item.durationSeconds {
                Text(TimeFormat.display(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.playerSecondary)
            }
            // 並べ替えられることを示すつまみ（長押しでドラッグ）
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.leading, 4)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .opacity(isPast ? 0.65 : 1)
        .contentShape(Rectangle())
        .task(id: item.resURI) { await lookUpCatalog() }
    }

    /// Apple のカタログで曲を照合して、日本語表記・アートワーク・Explicit かどうかを得る（再生画面と同じ照合）
    private func lookUpCatalog() async {
        let uri = item.resURI ?? ""
        guard let service = StreamingService.detect(in: uri) else { return }
        let query = item.songQuery
        // 表記を置き換えるのは、Sonos がローマ字で返す Apple Music の曲だけ
        let localizesNames = service.adapter.hasRomanizedNames && TrackNameLocalizer.needsLookup(query)
        // 調べ直すのは、行が見えている間だけ
        guard let match = await TrackNameLocalizer.shared.matchRetrying(query, while: { !Task.isCancelled }) else { return }
        // 曲名の表記と一緒に、再生画面と同じ高解像度のアートワークも得る
        if localizesNames, let localized = match.names(replacing: query) { names = localized }
        catalogArtwork = match.artworkURL
        explicit = match.explicit == true
    }
}
