import Foundation

/// 曲名・アーティスト名・アルバム名の表示用（日本語など、端末の言語での表記）
struct TrackNames: Equatable, Codable, Sendable {
    var title: String
    var artist: String
    var album: String?
}

/// 再生中の曲を Apple Music のカタログで引いて、表示と歌詞探しを良くするための情報を得る。
///
/// - 曲名の表記：Sonos が英語表記（ローマ字）で返す日本の曲名を、端末の言語の表記にする
///   （例: "Arukuaround / sakanaction" → 「アルクアラウンド / サカナクション」）
/// - アートワーク：Sonos が渡す 400×400 の画像の代わりに、1200×1200 の画像を使う
/// - ISRC：歌詞を録音ごとに探すのに使う
///
/// 照合のしかた
/// - カタログの曲 ID が分かる曲は ID で引く
/// - 分からない曲（ライブラリの曲、Spotify など）は、同じ検索を端末の言語と英語表記で送り、曲 ID で突き合わせる。
///   どちらかの表記で曲名が一致し、アーティストと長さ（±3 秒）も合うものだけを採用する
actor TrackNameLocalizer {
    static let shared = TrackNameLocalizer()

    /// 結果を保存するファイルと、カタログ（テストで差し替えるため）
    private let file: URL
    private let catalog: AppleMusicCatalog

    init(file: URL = TrackNameDiskCache.fileURL, catalog: AppleMusicCatalog = .shared) {
        self.file = file
        self.catalog = catalog
    }

    /// カタログで見つかった曲
    struct CatalogMatch: Sendable, Codable {
        var title: String
        var artist: String
        var album: String?
        var artworkURL: URL?
        /// Apple Music が決めた、ジャケットの背景色。nil は色がないか、以前の版で保存した結果
        var artworkColor: String?
        /// Explicit（E マーク）の曲か。nil は以前の版で保存した結果（まだ調べていない）
        var explicit: Bool?
        /// Apple Music のこの曲のページ（共有用）。nil は以前の版で保存した結果
        var songURL: URL?
        /// ミリ秒まで分かっている長さ（秒）。歌詞がどの版のものかを確かめるのに使う。nil は以前の版で保存した結果
        var duration: Double?
        /// 録音ごとの番号
        var isrc: String?
        /// 英語表記（日本の曲ではローマ字）。nil は以前の版で保存した結果
        var english: TrackNames?

        /// `query` の表記と違うときの、カタログの表記。同じなら nil
        func names(replacing query: SongQuery) -> TrackNames? {
            guard title != query.title || artist != query.artist else { return nil }
            return TrackNames(title: title, artist: artist, album: album ?? query.album)
        }
    }

    /// 調べた結果（nil は「見つからなかった」）。通信エラーなどで調べられなかった曲は入れない。
    /// 端末にも保存する（`TrackNameDiskCache`）。最初に使うときに読み込む
    private var cache: [String: CatalogMatch?] = [:]
    /// 各結果を調べた日時（端末に保存するときの期限に使う）
    private var savedAt: [String: Date] = [:]
    private var loadedFromDisk = false
    private var pendingSave: Task<Void, Never>?

    private func loadFromDiskIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        for (key, entry) in TrackNameDiskCache.load(from: file) where cache[key] == nil {
            cache[key] = .some(entry.match)
            savedAt[key] = entry.savedAt
        }
    }

    /// 期限内の結果。まだ調べていない、または期限切れなら nil
    private func fresh(_ key: String) -> CatalogMatch?? {
        guard let match = cache[key],
              TrackNameDiskCache.isFresh(.init(match: match, savedAt: savedAt[key] ?? .distantPast)) else { return nil }
        return .some(match)
    }

    private func remember(_ match: CatalogMatch?, for key: String) {
        cache[key] = .some(match)
        savedAt[key] = Date()
        // 続けて何曲も調べるので、まとめて 2 秒後に書き出す
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            await self.writeToDisk()
        }
    }

    private func writeToDisk() {
        var entries: [String: TrackNameDiskCache.Entry] = [:]
        for (key, match) in cache {
            entries[key] = TrackNameDiskCache.Entry(match: match, savedAt: savedAt[key] ?? Date())
        }
        TrackNameDiskCache.save(entries, to: file)
    }

    private var inflight: [String: Task<Outcome, Never>] = [:]
    /// Apple Music へのアクセスを許可していないので、調べようがないか
    private var lacksPermission = false

    private enum Outcome {
        case found(CatalogMatch)
        case notFound
        case retryLater
    }
    /// 端末の言語が日本語のときは日本語の表記で引く
    static var prefersJapanese: Bool {
        Locale.current.language.languageCode?.identifier == "ja"
    }

    /// 曲名を日本語表記にする必要があるか（端末の言語が日本語で、元の表記がすべて英数字のとき）
    static func needsLookup(_ query: SongQuery) -> Bool {
        guard prefersJapanese, !query.title.isEmpty else { return false }
        // 曲名とアーティスト名のどちらかが英数字だけなら調べる。Sonos は曲名だけ日本語で、
        // アーティスト名はローマ字のことがある（例：「ロックンロールは鳴り止まないっ / Shinsei kamattechan」）
        func isRomanized(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy(\.isASCII)
        }
        return isRomanized(query.title) || isRomanized(query.artist)
    }

    /// 歌詞を探すときに、再生元の名前に加えて使う別の表記（端末の言語の表記と、英語表記・ローマ字）。
    /// 日本の曲は、取得元によって日本語表記のことも英語表記・ローマ字のこともあり、片方だけでは歌詞を取りこぼす。
    /// 表示の日本語化と同じ結果を使うので、問い合わせは増えない。
    /// 通信エラーで調べられなかったときは nil（別の表記が無いと分かったときと、アクセスを許可していないときは空。
    /// 許可していないだけなのに nil にすると、歌詞を保存できず、曲を開くたびに探し直してしまう）
    func alternateNames(_ query: SongQuery) async -> [TrackNameVariant]? {
        guard let match = await match(query) else { return isPending(query) && !lacksPermission ? nil : [] }
        var names = [TrackNameVariant(title: match.title, artist: match.artist)]
        if let english = match.english { names.append(TrackNameVariant(title: english.title, artist: english.artist)) }
        var seen: Set = [TrackNameVariant(title: query.title, artist: query.artist)]
        return names.filter { seen.insert($0).inserted }
    }

    /// カタログをその曲名で探して見つかった録音（別の版や、同じ名前の別の曲も含む。表記ごとに 100 件まで）。
    /// 通信エラーで調べられなかったときは nil
    func recordings(of names: [TrackNameVariant]) async -> [RecordingDescription]? {
        let catalog = catalog
        let terms = names.prefix(2).map { "\(LyricsQuery.clean($0.title)) \(Self.primaryArtist($0.artist))" }
        let songs = try? await withThrowingTaskGroup(of: [AppleMusicCatalog.Song].self) { group in
            for term in terms {
                for offset in stride(from: 0, to: 100, by: 25) {
                    group.addTask {
                        try await catalog.songs(matching: term, language: AppleMusicCatalog.language, offset: offset).data
                    }
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        return songs?.compactMap(\.recording)
    }

    /// 端末の地域ごとにストアの表記が違うので、地域も鍵に含める
    static func cacheKey(_ query: SongQuery) -> String {
        let song = query.catalogSongID.map { "id:\($0)" }
            ?? "q:\(query.title)|\(query.artist)|\(query.album ?? "")|\(Int(query.duration))".lowercased()
        return "\(AppleMusicCatalog.storefront)|\(song)"
    }

    /// まだ結果が出ていない（通信エラーなどで調べられなかった）か。true なら、時間をおいてもう一度調べるとよい
    func isPending(_ query: SongQuery) -> Bool {
        guard !query.title.isEmpty else { return false }
        loadFromDiskIfNeeded()
        return fresh(Self.cacheKey(query)) == nil
    }

    /// カタログで曲を探す。通信エラーなどで調べられなかったときは、`isNeeded` の間、15 秒おきに 5 回まで調べ直す
    func matchRetrying(_ query: SongQuery, while isNeeded: @MainActor () -> Bool) async -> CatalogMatch? {
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(15)) }
            guard await isNeeded() else { return nil }
            if let match = await match(query) { return match }
            guard isPending(query) else { return nil }
        }
        return nil
    }

    /// カタログで曲を探す（結果は曲ごとに覚えておく）
    func match(_ query: SongQuery) async -> CatalogMatch? {
        guard !query.title.isEmpty else { return nil }
        let key = Self.cacheKey(query)
        loadFromDiskIfNeeded()
        if let cached = fresh(key) { return cached }
        if let running = inflight[key] {
            switch await running.value {
            case .found(let match): return match
            case .notFound: return nil
            case .retryLater: return cache[key] ?? nil
            }
        }

        let task = Task<Outcome, Never> { [weak self] in
            guard let self else { return .retryLater }
            return await self.lookup(query)
        }
        inflight[key] = task
        let outcome = await task.value
        inflight[key] = nil
        switch outcome {
        case .found(let match):
            remember(match, for: key)
            return match
        case .notFound:
            remember(nil, for: key)
            return nil
        case .retryLater:
            // 調べ直せなければ、期限の切れた結果を使う（日本語表記がローマ字に戻らないように）
            return cache[key] ?? nil
        }
    }

    /// カタログの曲 1 つの、端末の言語の表記と英語表記。片方の検索にしか出なかったときは、もう片方は nil
    struct Candidate: Sendable {
        var id: String
        var local: AppleMusicCatalog.Song.Attributes?
        var english: AppleMusicCatalog.Song.Attributes?

        fileprivate var names: [AppleMusicCatalog.Song.Attributes] { [local, english].compactMap { $0 } }

        /// 同じ問い合わせを 2 つの表記で送った返事を、曲 ID で突き合わせる（並びは英語表記の検索の順）
        static func joining(local: [AppleMusicCatalog.Song], english: [AppleMusicCatalog.Song]) -> [Candidate] {
            var order: [String] = []
            var found: [String: Candidate] = [:]
            for (songs, path) in [(english, \Candidate.english), (local, \Candidate.local)] {
                for song in songs where song.type == "songs" {
                    if found[song.id] == nil { order.append(song.id); found[song.id] = Candidate(id: song.id) }
                    found[song.id]?[keyPath: path] = song.attributes
                }
            }
            return order.compactMap { found[$0] }
        }
    }

    private func lookup(_ query: SongQuery) async -> Outcome {
        do {
            let found = try await find(query)
            lacksPermission = false
            guard var song = found else { return .notFound }
            // 片方の検索にしか出なかった表記を補う
            if song.local == nil { song.local = try await catalog.song(song.id, language: AppleMusicCatalog.language)?.attributes }
            if song.english == nil { song.english = try await catalog.song(song.id, language: AppleMusicCatalog.english)?.attributes }
            return Self.match(song).map(Outcome.found) ?? .notFound
        } catch {
            if case AppleMusicAPI.Failure.notAuthorized = error { lacksPermission = true } else { lacksPermission = false }
            return .retryLater
        }
    }

    private func find(_ query: SongQuery) async throws -> Candidate? {
        if let id = query.catalogSongID {
            let (local, english) = try await inBothLanguages { [catalog] in try await catalog.song(id, language: $0).map { [$0] } ?? [] }
            return Candidate.joining(local: local, english: english).first
        }
        let artist = Self.primaryArtist(query.artist)
        let term = "\(query.title) \(artist)"
        let songs = try await inBothLanguages { [catalog] in try await catalog.songs(matching: term, language: $0).data }
        let candidates = Candidate.joining(local: songs.local, english: songs.english)
        if let best = Self.best(of: candidates, for: query) { return best }

        // 曲名の書き方が違って見つからない曲は、アルバムの曲目から探す
        guard let album = query.album, !Self.normalized(album).isEmpty else { return nil }
        let albumTerm = "\(album) \(artist)"
        let albums = try await inBothLanguages { [catalog] in try await catalog.albums(matching: albumTerm, language: $0) }
        guard let albumID = (albums.english + albums.local).first(where: { found in
            found.attributes.map { Self.normalized($0.name) == Self.normalized(album) && Self.sharesArtist($0.artistName, query.artist) } == true
        })?.id else { return nil }
        let tracks = try await inBothLanguages { [catalog] in try await catalog.albumSongs(albumID, language: $0) }
        return Self.track(in: Candidate.joining(local: tracks.local, english: tracks.english), for: query)
    }

    /// 端末の言語と英語表記の両方で問い合わせる（端末の言語が英語なら 1 回）
    private func inBothLanguages<Item: Sendable>(
        _ ask: @escaping @Sendable (_ language: String) async throws -> [Item]
    ) async throws -> (local: [Item], english: [Item]) {
        guard AppleMusicCatalog.language != AppleMusicCatalog.english else {
            let items = try await ask(AppleMusicCatalog.english)
            return (items, items)
        }
        async let local = ask(AppleMusicCatalog.language)
        async let english = ask(AppleMusicCatalog.english)
        return try await (local, english)
    }

    private static func match(_ song: Candidate) -> CatalogMatch? {
        guard let local = song.local ?? song.english else { return nil }
        let english = song.english ?? local
        return CatalogMatch(title: local.name, artist: local.artistName, album: local.albumName,
                            artworkURL: local.artwork?.url(side: 1200), artworkColor: local.artwork?.bgColor, explicit: local.isExplicit,
                            songURL: local.url.flatMap(TrackShareLink.withoutTracking), duration: local.duration, isrc: local.isrc,
                            english: TrackNames(title: english.name, artist: english.artistName, album: english.albumName))
    }

    /// 検索結果から、曲名とアーティストが一致する曲を選ぶ。
    /// 同じ曲がシングルとアルバムの両方に入っていることがあり（例：Hey phone は「Hey phone - Single」と「yo,」）、
    /// 版によってアートワークや長さが違うので、再生元が示すアルバムの版を先に選ぶ
    /// 1. アルバムも長さも合う曲　2. 長さが合う曲　3. アルバムが合う曲（再生元の長さが正しくないことがあるため）
    static func best(of candidates: [Candidate], for query: SongQuery) -> Candidate? {
        let wanted = normalized(query.title)
        let sameName = candidates.filter { song in
            song.names.contains { normalized($0.name) == wanted } && song.names.contains { sharesArtist($0.artistName, query.artist) }
        }
        let album = normalized(query.album ?? "")
        func sameAlbum(_ song: Candidate) -> Bool { album.isEmpty || song.names.contains { normalized($0.albumName ?? "") == album } }
        func sameLength(_ song: Candidate) -> Bool { gap(song, query).map { $0 <= 3 } ?? true }
        return sameName.first { sameAlbum($0) && sameLength($0) }
            ?? sameName.first(where: sameLength)
            ?? (album.isEmpty ? nil : sameName.first(where: sameAlbum))
    }

    /// アルバムの曲目から探す。曲名が一致する曲が無ければ、長さが ±2 秒以内の曲がひとつだけのとき、その曲
    static func track(in album: [Candidate], for query: SongQuery) -> Candidate? {
        let wanted = normalized(query.title)
        if let same = album.first(where: { $0.names.contains { normalized($0.name) == wanted } }) { return same }
        let close = album.filter { song in gap(song, query).map { $0 <= 2 } ?? false }
        return close.count == 1 ? close.first : nil
    }

    /// 長さの差。どちらかの長さが分からなければ nil
    private static func gap(_ song: Candidate, _ query: SongQuery) -> Double? {
        guard query.duration > 0, let found = song.names.lazy.compactMap(\.duration).first else { return nil }
        return abs(found - query.duration)
    }

    /// 比較用：小文字にし、空白・記号の違いを無視する
    private static func normalized(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    /// "A, B & C" のような連名でも、最初の名前が相手に含まれていれば同じアーティストとみなす
    private static func sharesArtist(_ a: String, _ b: String) -> Bool {
        let first = normalized(primaryArtist(b))
        return !first.isEmpty && normalized(a).contains(first)
    }

    private static func primaryArtist(_ artist: String) -> String {
        var result = artist
        for separator in [", ", " & ", " feat. ", " ft. ", " x ", " / "] {
            if let range = result.range(of: separator, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    func removeAll() {
        pendingSave?.cancel()
        cache.removeAll()
        savedAt.removeAll()
        loadedFromDisk = true
        TrackNameDiskCache.removeAll(file)
    }
}

/// 曲名の日本語表記を調べた結果を、端末（Library/Caches/TrackNames.json）に保存する。
/// アプリを開き直すたびにキューの曲を調べ直さずに済むようにする。
///
/// - 見つかった結果は 30 日、「見つからなかった」は 1 日で期限切れにする
///   （取り違えた結果や、あとからカタログに追加された曲を取り直せるように）。
///   期限の切れた結果も 90 日までは残し、カタログに聞けないときに使う
/// - 件数が多くなりすぎないよう、新しいものから 5000 件まで残す
enum TrackNameDiskCache {
    struct Entry: Codable {
        var match: TrackNameLocalizer.CatalogMatch?
        var savedAt: Date
    }

    private static let foundLifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let missLifetime: TimeInterval = 24 * 60 * 60
    private static let keptLifetime: TimeInterval = 90 * 24 * 60 * 60
    private static let maxEntries = 5000

    static let fileURL: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("TrackNames.json")
    }()

    static func isFresh(_ entry: Entry) -> Bool {
        // 英語表記を持たない（以前の版で保存した）結果は調べ直す。調べ直せない間は、そのまま使う
        if let match = entry.match, match.english == nil { return false }
        return Date().timeIntervalSince(entry.savedAt) < (entry.match == nil ? missLifetime : foundLifetime)
    }

    /// 残しておく結果（期限の切れたものも含む）
    private static func isKept(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.savedAt) < (entry.match == nil ? missLifetime : keptLifetime)
    }

    static func load(from fileURL: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries.filter { isKept($0.value) }
    }

    static func save(_ entries: [String: Entry], to fileURL: URL) {
        var kept = entries.filter { isKept($0.value) }
        if kept.count > maxEntries {
            let newest = kept.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(maxEntries)
            kept = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func removeAll(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
