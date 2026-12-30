import Foundation

/// 曲名・アーティスト名・アルバム名の表示用（日本語など、端末の言語での表記）
struct TrackNames: Equatable, Sendable {
    var title: String
    var artist: String
    var album: String?
}

/// 再生中の曲を Apple のカタログ（iTunes Search API）で引いて、表示を良くするための情報を得る。
///
/// - 曲名の表記：Sonos が英語表記（ローマ字）で返す日本の曲名を、端末の言語の表記にする
///   （例: "Arukuaround / sakanaction" → 「アルクアラウンド / サカナクション」）
/// - アートワーク：Sonos が渡す 400×400 の画像の代わりに、1200×1200 の画像を使う
///
/// 照合のしかた
/// - カタログの曲IDが分かる曲は ID で引く
/// - 分からない曲（ライブラリの曲、Spotify など）は「曲名 アーティスト名」で検索し、長さが ±3 秒以内のものだけ採用する
actor TrackNameLocalizer {
    static let shared = TrackNameLocalizer()

    /// 結果を保存するファイルと、通信のしかた（テストで差し替えるため）
    private let file: URL
    private let fetch: @Sendable (URL) async -> Data?

    init(file: URL = TrackNameDiskCache.fileURL,
         fetch: @escaping @Sendable (URL) async -> Data? = { await HTTP.data(from: $0) }) {
        self.file = file
        self.fetch = fetch
    }

    /// カタログで見つかった曲
    struct CatalogMatch: Sendable, Codable {
        var title: String
        var artist: String
        var album: String?
        var artworkURL: URL?
        /// Explicit（E マーク）の曲か。nil は以前の版で保存した結果（まだ調べていない）
        var explicit: Bool?
        /// Apple Music のこの曲のページ（共有用）。nil は以前の版で保存した結果
        var songURL: URL?
        /// ミリ秒まで分かっている長さ（秒）。歌詞がどの版のものかを確かめるのに使う。nil は以前の版で保存した結果
        var duration: Double?

        /// `query` の表記と違うときの、カタログの表記。同じなら nil
        func names(replacing query: SongQuery) -> TrackNames? {
            guard title != query.title || artist != query.artist else { return nil }
            return TrackNames(title: title, artist: artist, album: album ?? query.album)
        }
    }

    /// 調べた結果（nil は「見つからなかった」）。回数制限や通信エラーで調べられなかった曲は入れない。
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

    /// アルバムごとの曲目（米国のストアの表記と、端末の地域のストアの表記）。
    /// 同じアルバムのほかの曲は、問い合わせずにここから引く（キューにアルバムが並ぶと、1 曲ずつ問い合わせて
    /// iTunes Search API の回数制限〈1 分あたり約 20 回〉にすぐ達し、ローマ字のまま残ってしまうため）
    private struct AlbumTracks {
        var us: [Song]
        var local: [Song]
    }
    private var albumCache: [String: AlbumTracks] = [:]

    /// アーティストごとの全曲一覧（米国のストア、最大 200 曲）。
    /// 米国のストアは、検索・アルバム一覧・アルバムの曲目に出てこない曲があっても、全曲一覧には入っていることが多い
    /// （例：神聖かまってちゃんの「Kessen No Hi」は検索で 0 件、アルバム「Tsundere」の曲目も 0 曲だが、全曲一覧にはある）
    private var artistSongsCache: [Int: [Song]] = [:]
    /// アーティストごとの全曲一覧（端末の地域のストア・表記）
    private var localArtistSongsCache: [Int: [Song]] = [:]

    /// 曲名が日本語・アーティスト名がローマ字の曲を、アーティストの地域のストアでの全曲一覧から曲名と長さで探す
    private func localArtistLookup(title: String, artist: String, album: String?, duration: Double) async -> Outcome {
        guard takeRequestSlot() else { return .retryLater }
        guard let found = await request("search", ["term": Self.primaryArtist(artist), "entity": "musicArtist",
                                                   "limit": "5", "country": "us", "media": "music"])
        else { return .retryLater }
        guard let artistID = found.first(where: { $0.artistName.map { Self.sharesArtist($0, artist) } ?? false })?.artistId
        else { return .notFound }
        var songs = localArtistSongsCache[artistID]
        if songs == nil {
            guard takeRequestSlot() else { return .retryLater }
            guard let list = await request("lookup", ["id": String(artistID), "entity": "song", "limit": "200",
                                                      "country": Self.country,
                                                      "lang": Self.prefersJapanese ? "ja_jp" : "en_us"])
            else { return .retryLater }
            songs = list.filter { $0.kind == "song" && $0.trackId != nil }
            localArtistSongsCache[artistID] = songs
        }
        let wanted = Self.normalized(title)
        let candidates = (songs ?? []).filter { song in
            guard song.trackName.map(Self.normalized) == wanted else { return false }
            guard duration > 0, let millis = song.trackTimeMillis else { return true }
            return abs(Double(millis) / 1000 - duration) <= 3
        }
        let pick = candidates.first { Self.sameAlbum($0, album) } ?? candidates.first
        return pick.map(Self.outcome) ?? .notFound
    }

    private func artistSongs(_ artistID: Int) async -> [Song]? {
        if let cached = artistSongsCache[artistID] { return cached }
        guard takeRequestSlot(),
              let songs = await request("lookup", ["id": String(artistID), "entity": "song", "limit": "200",
                                                   "country": "us"]) else { return nil }
        let list = songs.filter { $0.kind == "song" && $0.trackId != nil }
        artistSongsCache[artistID] = list
        return list
    }

    private static func albumKey(artist: String, album: String?) -> String? {
        guard let album, !normalized(album).isEmpty else { return nil }
        return normalized(primaryArtist(artist)) + "|" + normalized(album)
    }
    private var inflight: [String: Task<Outcome, Never>] = [:]

    private enum Outcome {
        case found(CatalogMatch)
        case notFound
        case retryLater
    }
    /// iTunes Search API は 1 分あたり 20 回程度までなので、それを超えないように間隔をあける
    private var recentRequests: [Date] = []
    private let maxRequestsPerMinute = 18

    /// 端末の言語が日本語のときは日本語の表記で引く
    private static var prefersJapanese: Bool {
        Locale.current.language.languageCode?.identifier == "ja"
    }

    private static var country: String {
        (Locale.current.region?.identifier ?? "JP").lowercased()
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

    /// 歌詞を探すときに、再生元の名前に加えて使う別の表記。
    /// - 英語表記・ローマ字の曲（Sonos の Apple Music）：端末の言語の表記（日本語）。表示の日本語化と同じ結果を使う
    /// - 日本語表記の曲（AirPlay など）：米国のストアの表記（英語表記・ローマ字）
    /// lrc.red は英語表記・ローマ字で、Deezer は日本語表記で登録されていることが多く、片方だけでは歌詞を取りこぼす。
    /// 回数制限や通信エラーで調べられなかったときは nil（別の表記が無いと分かったときは空）
    func alternateNames(_ query: SongQuery) async -> [TrackNameVariant]? {
        let title = query.title, artist = query.artist
        var names: [TrackNameVariant] = []
        var unknown = false
        // 英語表記・ローマ字が混じる名前（「Lemon / 米津玄師」「Anti-Hero / テイラー・スウィフト」）は、両方を調べる
        if Self.needsLookup(query) {
            if let match = await match(query) {
                if match.title != title || match.artist != artist {
                    names.append(TrackNameVariant(title: match.title, artist: match.artist))
                }
            } else if isPending(query) {
                unknown = true
            }
        }
        if !(title + artist).unicodeScalars.allSatisfy(\.isASCII) {
            switch await englishNames(title: title, artist: artist, duration: query.duration) {
            case .found(let english): if !names.contains(english) { names.append(english) }
            case .none: break
            case .unknown: unknown = true
            }
        }
        return unknown && names.isEmpty ? nil : names
    }

    /// カタログをその曲名で探して見つかった録音（別の版や、同じ名前の別の曲も含む）。
    /// 回数制限や通信エラーで調べられなかったときは nil
    func recordings(of names: [TrackNameVariant]) async -> [RecordingDescription]? {
        var found: [RecordingDescription] = []
        for name in names.prefix(2) {
            guard takeRequestSlot(),
                  let songs = await request("search", ["term": "\(LyricsQuery.clean(name.title)) \(Self.primaryArtist(name.artist))",
                                                       "entity": "song", "limit": "200", "media": "music",
                                                       "country": Self.country]) else { return nil }
            found += songs.compactMap { song in
                guard song.kind == "song", let title = song.trackName, let artist = song.artistName else { return nil }
                return RecordingDescription(title: title, artist: artist, album: song.collectionName,
                                            length: song.duration.map(TrackLength.exact))
            }
        }
        return found
    }

    private enum EnglishNames {
        case found(TrackNameVariant)
        /// 見つからない、または英語表記も同じ
        case none
        /// 回数制限や通信エラーで調べられなかった
        case unknown
    }

    /// 日本語表記の曲の、米国のストアでの表記（調べられた結果だけを覚えておく）
    private var englishCache: [String: TrackNameVariant?] = [:]

    private func englishNames(title: String, artist: String, duration: Double) async -> EnglishNames {
        let key = "\(title)|\(artist)|\(Int(duration))".lowercased()
        if let cached = englishCache[key] { return cached.map(EnglishNames.found) ?? .none }
        // 端末の地域のストアで、曲名・アーティスト名・長さが合う曲を探し、その曲 ID を米国のストアで引く
        guard takeRequestSlot(),
              let results = await request("search", ["term": "\(title) \(Self.primaryArtist(artist))",
                                                     "entity": "song", "limit": "10", "media": "music",
                                                     "country": Self.country]) else { return .unknown }
        let wanted = Self.normalized(LyricsQuery.clean(title))
        // 合う曲をすべて米国のストアで引く（日本だけの版〈例：Anti-Hero の日本盤〉は米国のストアに無い）
        let ids = results.filter { song in
            guard song.kind == "song", song.trackId != nil,
                  song.trackName.map({ Self.normalized(LyricsQuery.clean($0)) }) == wanted,
                  song.artistName.map({ Self.sharesArtist($0, artist) || Self.sharesArtist(artist, $0) }) == true
            else { return false }
            guard duration > 0, let millis = song.trackTimeMillis else { return true }
            return abs(Double(millis) / 1000 - duration) <= 3
        }.compactMap(\.trackId).prefix(10)
        guard !ids.isEmpty else {
            englishCache[key] = .some(nil)
            return .none
        }
        guard takeRequestSlot(),
              let us = await request("lookup", ["id": ids.map(String.init).joined(separator: ","), "country": "us",
                                                "media": "music"]) else { return .unknown }
        let found = us.first { $0.kind == "song" }.flatMap { song -> TrackNameVariant? in
            guard let name = song.trackName, let artistName = song.artistName,
                  name != title || artistName != artist else { return nil }
            return TrackNameVariant(title: name, artist: artistName)
        }
        englishCache[key] = .some(found)
        return found.map(EnglishNames.found) ?? .none
    }

    /// 端末の地域ごとにストアの表記が違うので、地域も鍵に含める
    static func cacheKey(_ query: SongQuery) -> String {
        let song = query.catalogSongID.map { "id:\($0)" }
            ?? "q:\(query.title)|\(query.artist)|\(query.album ?? "")|\(Int(query.duration))".lowercased()
        return "\(country)|\(song)"
    }

    /// まだ結果が出ていない（回数制限や通信エラーで調べられなかった）か。true なら、時間をおいてもう一度調べるとよい
    func isPending(_ query: SongQuery) -> Bool {
        guard !query.title.isEmpty else { return false }
        loadFromDiskIfNeeded()
        return fresh(Self.cacheKey(query)) == nil
    }

    /// カタログで曲を探す。回数制限や通信エラーで調べられなかったときは、`isNeeded` の間、15 秒おきに 5 回まで調べ直す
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

    /// 曲を特定するしかた
    ///
    /// - カタログの曲 ID が分かる曲：その ID で引く
    /// - 分からない曲（ライブラリの曲など）：Sonos が返す英語表記（ローマ字）の曲名・アーティスト名で
    ///   **米国のストア**を検索する。米国のストアの表記は Sonos と同じなので、曲名が一致するものだけを採用できる。
    ///   （以前は長さだけで照合していたため、同じアーティストの長さが近い別の曲〈pink flamingo → Fallpoi〉を
    ///    取り違えることがあった）
    /// - 見つけた曲 ID を、端末の言語のストアで引き直して表示用の名前とアートワークを得る
    private func lookup(_ query: SongQuery) async -> Outcome {
        let title = query.title, artist = query.artist, album = query.album, duration = query.duration
        var songID = query.catalogSongID
        /// 米国のストアで見つけた曲（端末の地域のストアにその ID がないときに使う）
        var usSong: Song?
        // 同じアルバムの曲目をすでに取ってあれば、問い合わせずにそこから探す
        if songID == nil, let key = Self.albumKey(artist: artist, album: album), let tracks = albumCache[key],
           let song = Self.track(in: tracks, title: title, duration: duration) {
            return Self.outcome(song)
        }
        // 曲名がすでに端末の言語の表記（日本語）で、アーティスト名だけローマ字のとき：
        // 米国のストアの曲名はローマ字なので照合できない。アーティストの、端末の地域のストアでの全曲一覧から探す
        if songID == nil, !title.unicodeScalars.allSatisfy(\.isASCII) {
            return await localArtistLookup(title: title, artist: artist, album: album, duration: duration)
        }
        if songID == nil {
            guard takeRequestSlot() else { return .retryLater }
            let query = ["term": "\(title) \(Self.primaryArtist(artist))", "entity": "song", "limit": "15",
                         "country": "us", "media": "music"]
            guard let results = await request("search", query) else { return .retryLater }
            // 同じ曲がシングルとアルバムの両方に入っていることがある（例：Hey phone は「Hey phone - Single」と
            // 「yo,」）。版によってアートワークが違うので、Sonos が示すアルバムと同じ版を選ぶ
            let sameAlbum = Self.bestMatch(in: results, title: title, artist: artist, duration: duration, album: album)
            let anyAlbum = sameAlbum ?? Self.bestMatch(in: results, title: title, artist: artist, duration: duration)
            var chosen = sameAlbum
            if chosen == nil {
                // 同じアルバムの版が検索に出ない：Explicit の版（Apple の検索は Explicit の曲を返さない）か、
                // 検索の上位に入らなかった版。アーティストのアルバム一覧と曲目から探す
                switch await explicitFallback(results: results, title: title, artist: artist, album: album,
                                              duration: duration) {
                case .found(let song, let isSameAlbum):
                    // アルバムが一致しなかったときは、検索で見つかった版を優先する
                    chosen = (isSameAlbum || anyAlbum == nil) ? song : anyAlbum
                case .notFound:
                    chosen = anyAlbum
                case .retryLater:
                    guard let anyAlbum else { return .retryLater }
                    chosen = anyAlbum
                }
            }
            guard let chosen else { return .notFound }
            songID = chosen.trackId.map(String.init)
            usSong = chosen
            guard songID != nil else { return .notFound }
            // 曲 ID の代わりにアルバムの曲目をまとめて引く（問い合わせ 1 回で、同じアルバムのほかの曲の分もそろう）
            if let collectionID = chosen.collectionId, Self.sameAlbum(chosen, album),
               let key = Self.albumKey(artist: artist, album: album) {
                guard takeRequestSlot() else { return .retryLater }
                if let local = await localTracks(albumID: collectionID) {
                    let us = results.filter { $0.collectionId == collectionID && $0.kind == "song" }
                    albumCache[key] = AlbumTracks(us: us.isEmpty ? [chosen] : us, local: local)
                    if let song = local.first(where: { $0.trackId == chosen.trackId }) { return Self.outcome(song) }
                }
            }
        }
        guard let songID, takeRequestSlot() else { return .retryLater }
        // 同じ曲の別の版（同じアーティスト・同じ曲名）も一緒に引く。選んだ版が端末の地域のストアにないとき
        // （例：「… (International Version)」）でも、別の版から地域の表記の曲名・アーティスト名が分かる
        let alternates = usSong.map { chosen in
            ((chosen.artistId.flatMap { artistSongsCache[$0] }) ?? [])
                .filter { $0.trackId != chosen.trackId && $0.trackName.map(Self.normalized) == chosen.trackName.map(Self.normalized) }
                .compactMap(\.trackId).prefix(4).map(String.init)
        } ?? []
        let query = ["id": ([songID] + alternates).joined(separator: ","), "country": Self.country,
                     "lang": Self.prefersJapanese ? "ja_jp" : "en_us", "media": "music"]
        guard let results = await request("lookup", query) else { return .retryLater }
        let localSongs = results.filter { $0.kind == "song" }
        if let found = localSongs.first(where: { $0.trackId.map(String.init) == songID }) {
            return Self.outcome(found)
        }
        // 選んだ版が地域のストアにない：米国のストアの情報を使い（アートワークはその版のもの）、
        // 名前だけは別の版の地域の表記を使う。別の版もなければ米国の表記のまま
        guard let us = usSong else { return localSongs.first.map(Self.outcome) ?? .notFound }
        guard let other = localSongs.first, let title = other.trackName, let artistName = other.artistName else {
            return Self.outcome(us)
        }
        return .found(CatalogMatch(title: title, artist: artistName, album: us.collectionName,
                                   artworkURL: Self.largeArtwork(us.artworkUrl100), explicit: us.isExplicit,
                                   songURL: us.songURL, duration: us.duration))
    }

    private static func outcome(_ song: Song) -> Outcome {
        guard let title = song.trackName, let artist = song.artistName else { return .notFound }
        return .found(CatalogMatch(title: title, artist: artist, album: song.collectionName,
                                   artworkURL: largeArtwork(song.artworkUrl100), explicit: song.isExplicit,
                                   songURL: song.songURL, duration: song.duration))
    }

    /// アルバムの曲目から、Sonos が示す曲を探す
    /// 1. 米国のストアの表記（Sonos と同じローマ字）で曲名が一致する曲 → 同じ ID の地域の表記
    /// 2. 地域の表記で曲名が一致する曲（「Ham」のように日本語表記も同じ曲）
    /// 3. 長さが ±2 秒以内の曲がアルバム内にひとつだけなら、その曲
    private static func track(in album: AlbumTracks, title: String, duration: Double) -> Song? {
        let wanted = normalized(title)
        if let us = album.us.first(where: { $0.trackName.map(normalized) == wanted }) {
            return album.local.first { $0.trackId == us.trackId } ?? us
        }
        if let same = album.local.first(where: { $0.trackName.map(normalized) == wanted }) { return same }
        guard duration > 0 else { return nil }
        let close = album.local.filter { song in
            guard let millis = song.trackTimeMillis else { return false }
            return abs(Double(millis) / 1000 - duration) <= 2
        }
        return close.count == 1 ? close.first : nil
    }

    /// 端末の地域のストアでのアルバムの曲目
    private func localTracks(albumID: Int) async -> [Song]? {
        guard let tracks = await request("lookup", ["id": String(albumID), "entity": "song", "limit": "200",
                                                    "country": Self.country,
                                                    "lang": Self.prefersJapanese ? "ja_jp" : "en_us"])
        else { return nil }
        return tracks.filter { $0.kind == "song" && $0.trackId != nil }
    }

    /// 曲名が一致し、アーティストも合い、長さも ±3 秒以内の曲。`album` を渡すと、そのアルバムの版だけ
    private static func bestMatch(in songs: [Song], title: String, artist: String, duration: Double,
                                  album: String? = nil) -> Song? {
        let wanted = normalized(title)
        return songs.first { song in
            guard song.kind == "song", song.trackId != nil, let name = song.trackName,
                  normalized(name) == wanted else { return false }
            if let album, !sameAlbum(song, album) { return false }
            // 同名の別の曲（カバーなど）を避けるため、アーティストと長さも確かめる
            if let found = song.artistName, !sharesArtist(found, artist) { return false }
            if duration > 0, let millis = song.trackTimeMillis, abs(Double(millis) / 1000 - duration) > 3 { return false }
            return true
        }
    }

    /// Explicit の曲を、アーティストのアルバムの曲目から探す。
    /// 1. アーティスト ID を、検索結果（同じアーティストのほかの曲）かアーティスト検索から得る
    /// 2. アーティストのアルバム一覧（Explicit のアルバムも含まれる）を取る
    /// 3. Sonos が示すアルバム名と同じアルバムがあればその曲目を、なければアルバムをまとめて曲目を取り、曲名で照合する
    private enum FallbackResult {
        case found(Song, sameAlbum: Bool)
        case notFound
        case retryLater
    }

    private func explicitFallback(results: [Song], title: String, artist: String, album: String?,
                                  duration: Double) async -> FallbackResult {
        var artistID = results.first { song in
            song.artistName.map { Self.sharesArtist($0, artist) } ?? false
        }?.artistId
        if artistID == nil {
            guard takeRequestSlot() else { return .retryLater }
            let found = await request("search", ["term": Self.primaryArtist(artist), "entity": "musicArtist",
                                                 "limit": "5", "country": "us", "media": "music"])
            artistID = found?.first { $0.artistName.map { Self.sharesArtist($0, artist) } ?? false }?.artistId
        }
        guard let artistID else { return .notFound }

        // まず全曲一覧から探す（アーティストごとに 1 回の問い合わせで、ほかの曲にも使い回せる）
        var otherVersion: Song?
        if let songs = await artistSongs(artistID) {
            if let same = Self.bestMatch(in: songs, title: title, artist: artist, duration: duration, album: album) {
                return .found(same, sameAlbum: true)
            }
            // 同じアルバムの版がなければ、別の版を候補に残し、アルバムの曲目でも探す
            otherVersion = Self.bestMatch(in: songs, title: title, artist: artist, duration: duration)
        }
        switch await albumFallback(artistID: artistID, title: title, artist: artist, album: album, duration: duration) {
        case .found(let song, let isSameAlbum):
            if !isSameAlbum, let otherVersion { return .found(otherVersion, sameAlbum: false) }
            return .found(song, sameAlbum: isSameAlbum)
        case .notFound:
            return otherVersion.map { .found($0, sameAlbum: false) } ?? .notFound
        case .retryLater:
            return otherVersion.map { .found($0, sameAlbum: false) } ?? .retryLater
        }
    }

    /// アーティストのアルバム一覧から、Sonos が示すアルバム（なければアルバムをまとめて）の曲目を引いて探す
    private func albumFallback(artistID: Int, title: String, artist: String, album: String?,
                               duration: Double) async -> FallbackResult {
        guard takeRequestSlot() else { return .retryLater }
        guard let albums = await request("lookup", ["id": String(artistID), "entity": "album", "limit": "200",
                                                    "country": "us"])?.filter({ $0.collectionId != nil && $0.kind == nil })
        else { return .retryLater }

        var albumIDs = albums.compactMap(\.collectionId)
        var sameAlbumID: Int?
        if let album, let same = albums.first(where: { $0.collectionName.map(Self.normalized) == Self.normalized(album) }),
           let id = same.collectionId {
            albumIDs = [id]
            sameAlbumID = id
        }
        guard !albumIDs.isEmpty else { return .notFound }
        guard takeRequestSlot() else { return .retryLater }
        guard let tracks = await request("lookup", ["id": albumIDs.prefix(30).map(String.init).joined(separator: ","),
                                                    "entity": "song", "limit": "200", "country": "us"])
        else { return .retryLater }
        // アルバムが特定できたら、地域の表記の曲目も取ってまとめて覚える（同じアルバムのほかの曲は問い合わせ不要になる）。
        // 米国のストアにはアルバムの情報だけあって、曲が配信されていないこともある
        // （例：ずっと真夜中でいいのに。の「朗らかな皮膚とて不服」）。そのときも地域の曲目から曲名か長さで探せる
        if let sameAlbumID, let key = Self.albumKey(artist: artist, album: album) {
            guard takeRequestSlot() else { return .retryLater }
            guard let local = await localTracks(albumID: sameAlbumID) else { return .retryLater }
            let entry = AlbumTracks(us: tracks.filter { $0.kind == "song" && $0.trackId != nil }, local: local)
            albumCache[key] = entry
            guard let song = Self.track(in: entry, title: title, duration: duration) else { return .notFound }
            return .found(song, sameAlbum: true)
        }
        if let song = Self.bestMatch(in: tracks, title: title, artist: artist, duration: duration) {
            return .found(song, sameAlbum: Self.sameAlbum(song, album))
        }
        return .notFound
    }

    /// 曲が、Sonos が示すアルバムの版か（アルバム名が分からないときは問わない）
    private static func sameAlbum(_ song: Song, _ album: String?) -> Bool {
        guard let album, !normalized(album).isEmpty else { return true }
        return song.collectionName.map(normalized) == normalized(album)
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

    /// 100×100 の画像URLを 1200×1200 に差し替える（Apple の画像サーバーは URL の大きさ指定で拡大版を返す）
    private static func largeArtwork(_ url: String?) -> URL? {
        guard let url, url.contains("100x100") else { return nil }
        return URL(string: url.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
            .replacingOccurrences(of: "100x100", with: "1200x1200"))
    }

    func removeAll() {
        pendingSave?.cancel()
        cache.removeAll()
        savedAt.removeAll()
        loadedFromDisk = true
        TrackNameDiskCache.removeAll(file)
        albumCache.removeAll()
        artistSongsCache.removeAll()
        localArtistSongsCache.removeAll()
        englishCache.removeAll()
    }

    private func takeRequestSlot() -> Bool {
        let now = Date()
        recentRequests.removeAll { now.timeIntervalSince($0) > 60 }
        guard recentRequests.count < maxRequestsPerMinute else { return false }
        recentRequests.append(now)
        return true
    }

    private struct Response: Decodable { let results: [Song] }
    private struct Song: Decodable {
        let kind: String?
        let trackId: Int?
        let artistId: Int?
        let collectionId: Int?
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let trackTimeMillis: Int?
        let artworkUrl100: String?
        let trackExplicitness: String?
        let trackViewUrl: String?

        var duration: Double? { trackTimeMillis.map { Double($0) / 1000 } }
        var isExplicit: Bool { trackExplicitness == "explicit" }
        var songURL: URL? { trackViewUrl.flatMap(TrackShareLink.withoutTracking) }
    }

    private func request(_ path: String, _ query: [String: String]) async -> [Song]? {
        var components = URLComponents(string: "https://itunes.apple.com/\(path)")!
        components.queryItems = HTTP.queryItems(query)
        guard let url = components.url, let data = await fetch(url) else { return nil }
        return (try? JSONDecoder().decode(Response.self, from: data))?.results
    }
}

/// 曲名の日本語表記を調べた結果を、端末（Library/Caches/TrackNames.json）に保存する。
/// アプリを開き直すたびにキューの曲を調べ直して、iTunes Search API の回数制限に当たらないようにする。
///
/// - 見つかった結果は 30 日、「見つからなかった」は 1 日で期限切れにする
///   （取り違えた結果や、あとからカタログに追加された曲を取り直せるように）。
///   期限の切れた結果も 90 日までは残し、カタログに聞けないとき（回数制限など）に使う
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
        Date().timeIntervalSince(entry.savedAt) < (entry.match == nil ? missLifetime : foundLifetime)
    }

    /// 残しておく結果（期限の切れたものも含む）
    private static func isKept(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.savedAt) < (entry.match == nil ? missLifetime : keptLifetime)
    }

    static func load(from fileURL: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries.filter { _, entry in
            // Explicit かどうか・曲のページ・長さを持たない（以前の版で保存した）結果は調べ直す
            if let match = entry.match, match.explicit == nil || match.songURL == nil || match.duration == nil { return false }
            return isKept(entry)
        }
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
