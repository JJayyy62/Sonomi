import Foundation
import Observation

/// ホームの「最近再生した項目」（Apple Music）。
///
/// Sonos で流したものは Apple Music の再生履歴に載らないので、Sonomi から流したものを端末に記録し、Apple の履歴と混ぜて新しい順に並べる。
/// Apple の履歴には日時がなく、順番しか分からない。前に読んだときより上に来たものを、読み直した時刻に聴いたものとして扱う
@MainActor @Observable
final class RecentPlays {
    static let shared = RecentPlays()

    private struct Entry: Codable {
        var collection: CatalogCollection
        var date: Date
    }

    private struct Saved: Codable {
        var entries: [Entry] = []
        /// 前に読んだ Apple の履歴の順（`key`）
        var appleOrder: [String] = []
    }

    private var saved: Saved
    var items: [CatalogCollection] { saved.entries.map(\.collection) }

    private static let storageKey = "recentPlays"
    private static let limit = 30
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    /// Sonomi から流したものを記録する
    func add(_ collection: CatalogCollection, at date: Date) {
        update { $0.entries = Self.adding(collection, at: date, to: $0.entries) }
    }

    /// Apple の再生履歴（新しい順）を混ぜる
    func merge(_ apple: [CatalogCollection], at date: Date) {
        let order = apple.map(Self.key)
        update { saved in
            let played = Self.newlyPlayed(in: order, since: saved.appleOrder)
            for (index, collection) in apple.enumerated() {
                let known = saved.entries.firstIndex { Self.key($0.collection) == order[index] }
                if index < played {
                    saved.entries = Self.adding(collection, at: date - Double(index) / 1000, to: saved.entries)
                } else if let known {
                    // 題名やジャケットが変わっていることがある
                    if saved.entries[known].collection.id == collection.id { saved.entries[known].collection = collection }
                } else {
                    // いつ聴いたか分からない古いもの。分かっているものの後ろに並べる
                    saved.entries.append(Entry(collection: collection, date: Date(timeIntervalSinceReferenceDate: -Double(index))))
                }
            }
            saved.appleOrder = order
        }
    }

    private func update(_ change: (inout Saved) -> Void) {
        var next = saved
        change(&next)
        next.entries = Array(next.entries.sorted { $0.date > $1.date }.prefix(Self.limit))
        saved = next
        defaults.set(try? JSONEncoder().encode(next), forKey: Self.storageKey)
    }

    private static func adding(_ collection: CatalogCollection, at date: Date, to entries: [Entry]) -> [Entry] {
        let key = key(collection)
        let old = entries.first { Self.key($0.collection) == key }
        // 自分のプレイリストは、作った人の名前が分かる再生履歴のほうの情報を残す
        let keepsOld = collection.kind == .playlist && collection.serviceID.hasPrefix("p.")
        return [Entry(collection: keepsOld ? old?.collection ?? collection : collection, date: date)]
            + entries.filter { Self.key($0.collection) != key }
    }

    /// 前に読んだときより後に聴いたものの数（先頭から）。残りが前と同じ順に並ぶ、いちばん少ない数にする。
    /// 終わりにある知らないものは、上の項目が消えて現れた古いものなので数えない
    private static func newlyPlayed(in order: [String], since old: [String]) -> Int {
        guard !old.isEmpty else { return order.count }
        let known = (order.lastIndex { old.contains($0) } ?? order.count - 1) + 1
        return (0...known).first { count in
            let positions = order[count..<known].map { old.firstIndex(of: $0) ?? -1 }
            return !positions.contains(-1) && zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 }
        } ?? known
    }

    /// 同じものを見分ける鍵。ライブラリのアルバムはカタログの ID で、自分のプレイリストは
    /// ライブラリ（p.）と再生履歴（pl.u-）で ID が違うので題名で見分ける
    private static func key(_ collection: CatalogCollection) -> String {
        let id = collection.catalogID ?? collection.serviceID
        if collection.kind == .playlist, id.hasPrefix("p.") || id.hasPrefix("pl.u-") { return "mine-\(collection.title)" }
        return "\(collection.kind.rawValue)-\(id)"
    }
}

// MARK: Sonomi から流したもの

extension RecentPlays {
    /// 曲は、入っているアルバムを記録する（Apple Music の履歴と同じ）。Spotify は Spotify の履歴に載るので記録しない
    func record(_ content: ServiceContent, at date: Date = Date()) async {
        guard content.service == .appleMusic, let collection = await Self.collection(of: content) else { return }
        add(collection, at: date)
    }

    private static func collection(of content: ServiceContent) async -> CatalogCollection? {
        let adapter = content.service.adapter
        if content.kind == .track {
            // 自分で取り込んだ曲（i.）はカタログになく、アルバムを調べられない
            guard !content.id.isEmpty, content.id.allSatisfy(\.isNumber) else { return nil }
            return try? await adapter.album(ofSong: content.id)
        }
        let plain = CatalogCollection(service: content.service, kind: content.kind, serviceID: content.id, title: content.title,
                                      subtitle: "", catalogID: content.catalogID)
        return await adapter.details(of: plain)?.collection ?? plain
    }

    /// Sonos のお気に入りや一覧の項目が指す、Apple Music の曲・アルバム・プレイリスト
    nonisolated static func content(of item: DIDLItem) -> ServiceContent? {
        guard let uri = item.resURI?.removingPercentEncoding, StreamingService.detect(item) == .appleMusic else { return nil }
        if let found = StreamingService.appleMusic.adapter.collection(inFavorite: uri) {
            return ServiceContent(service: .appleMusic, kind: found.kind, id: found.id, title: item.title)
        }
        return CatalogTrack(item)?.content
    }
}
