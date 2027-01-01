import CryptoKit
import Foundation

/// 歌詞を端末（Library/Caches/Lyrics）に保存して、アプリを開き直しても通信なしで表示できるようにする。
///
/// - 見つかった歌詞と「インストゥルメンタル」は 30 日、「見つからなかった」は 1 日で期限切れにする
///   （あとから歌詞が追加・改善されたときに取り直せるように）。期限の切れた歌詞も 90 日までは残し、
///   取り直す間と、取得元が落ちていて取り直せないときに使う
/// - 歌詞の翻訳も、翻訳先の言語ごとに 90 日保存する（同じ曲を毎回訳し直さないため）。
///   予備のモデルで訳したものは 3 日
/// - Caches フォルダなので、端末の空きが少ないときは iOS が消すことがある
actor LyricsDiskCache {
    static let shared = LyricsDiskCache(sharedTranslations: { await TranslationSharing.folder() })

    private static let foundLifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let missLifetime: TimeInterval = 24 * 60 * 60
    /// 期限が切れたあとも含めて、歌詞を残しておく長さ
    private static let keptLifetime: TimeInterval = 90 * 24 * 60 * 60
    /// いまの保存の鍵（`LyricsStore.diskKey` の v18）にした日時（2026-12-31 03:25 JST）。それより前に保存した歌詞は、もう読まれない。
    /// 鍵の版を上げたら、ここも変える
    private static let currentKeySince = Date(timeIntervalSince1970: 1_798_655_159)

    private struct Entry: Codable {
        enum Kind: String, Codable { case synced, plain, instrumental, notFound }
        var kind: Kind
        var lines: [LyricLine]?
        var plain: [String]?
        var source: LyricsSource?
        var savedAt: Date
        /// 「見つからない」を、すべての取得元が答えた上で決めたか。
        /// これが無い「見つからない」は、取得元が落ちていても保存していたころのものなので使わない
        var checkedAll: Bool?
        /// LyricsDB の均等に割った単語を、行の短い曲では残すようにしてから保存したか。
        /// これが無い LyricsDB の行単位の歌詞は、単語を外しただけかもしれないので使わない
        var keepsShortEvenSplits: Bool? = true

        var mayHaveLostShortEvenSplits: Bool {
            source == .lyricsDB && kind == .synced && keepsShortEvenSplits != true
                && lines?.contains(where: \.isWordSynced) != true
        }
    }

    private let directory: URL
    /// ほかの端末と翻訳を共有するフォルダ。iCloud を使えなければ nil
    private let sharedTranslations: @Sendable () async -> SharedTranslationFolder?

    /// `directory`：保存する場所（テストで別の場所を使うため）
    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Lyrics", isDirectory: true),
         sharedTranslations: @escaping @Sendable () async -> SharedTranslationFolder? = { nil }) {
        self.directory = directory
        self.sharedTranslations = sharedTranslations
    }

    private func fileURL(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).hexString
        return directory.appendingPathComponent(hash).appendingPathExtension("json")
    }

    /// 保存してある歌詞。なければ、または期限切れなら nil
    /// - Parameter allowingExpired: 期限の切れた歌詞も返すか（「見つからない」は返さない）
    func load(_ key: String, allowingExpired: Bool = false) -> (LyricsStore.State, LyricsSource?)? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        let age = Date().timeIntervalSince(entry.savedAt)
        guard age < (entry.kind == .notFound ? Self.missLifetime : Self.keptLifetime),
              entry.kind != .notFound || entry.checkedAll == true,
              !entry.mayHaveLostShortEvenSplits,
              // 取得元の優先順位を変える前に保存したものは、順番が変わった取得元なら探し直す
              !LyricsOrderChange.isOutdated(source: entry.source, isUntimed: entry.kind == .plain, savedAt: entry.savedAt)
        else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard allowingExpired || age < Self.foundLifetime else { return nil }
        switch entry.kind {
        case .synced: return entry.lines.map { (.synced($0), entry.source) }
        case .plain: return entry.plain.map { (.plain($0), entry.source) }
        case .instrumental: return (.instrumental, entry.source)
        case .notFound: return (.notFound, nil)
        }
    }

    /// 結果を保存する（読み込み中・通信エラーは保存しない）
    func save(_ key: String, state: LyricsStore.State, source: LyricsSource?) {
        let entry: Entry
        switch state {
        case .synced(let lines): entry = Entry(kind: .synced, lines: lines, source: source, savedAt: Date())
        case .plain(let lines): entry = Entry(kind: .plain, plain: lines, source: source, savedAt: Date())
        case .instrumental: entry = Entry(kind: .instrumental, source: source, savedAt: Date())
        case .notFound: entry = Entry(kind: .notFound, savedAt: Date(), checkedAll: true)
        case .idle, .loading, .failed: return
        }
        guard let data = try? JSONEncoder().encode(entry) else { return }
        sweepLyrics()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    /// 二度と読まれない歌詞を消す（アプリを開いてから最初に保存するときに 1 回だけ）：以前の鍵で保存したものと、期限を過ぎたもの
    private func sweepLyrics() {
        guard !sweptLyrics else { return }
        sweptLyrics = true
        let saved = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in saved where url.pathExtension == "json" {
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            else { continue }
            if modified < Self.currentKeySince || Date().timeIntervalSince(modified) > Self.keptLifetime {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
    private var sweptLyrics = false

    // MARK: 翻訳

    /// 保存してある翻訳。なければ、または期限切れなら nil。
    /// iCloud を使えれば、ほかの端末の訳も見て、どの端末でも同じ訳を選ぶ。
    /// 鍵（`LyricsTranslationEngine.cacheKey`）に頼み方の指紋が入っているので、以前の方式の訳は見つからない
    func loadTranslation(_ key: String) async -> LyricsTranslationEngine.Translation? {
        await settledTranslation(key)?.translation
    }

    /// 訳を保存し、共有する。
    /// - Parameter revision: 訳し直しのときは `nextTranslationRevision` の値
    /// - Returns: 使う訳。ほかの端末が先に訳していれば、そちらの訳
    @discardableResult
    func saveTranslation(_ key: String, _ translation: LyricsTranslationEngine.Translation,
                         revision: Int = 0) async -> LyricsTranslationEngine.Translation {
        sweepTranslations()
        let new = SavedTranslation(translation: translation, savedAt: Date(), revision: revision)
        let id = Self.translationID(key)
        if let winner = SavedTranslation.winner(localTranslation(id), new) { write(winner, id: id) }
        return await settledTranslation(key)?.translation ?? translation
    }

    /// 「翻訳をやり直す」で作る訳に付ける番号。いまある訳のどれよりも優先されるようにする
    func nextTranslationRevision(_ key: String) async -> Int {
        (await settledTranslation(key)?.revision ?? 0) + 1
    }

    /// この端末に保存してある訳のうち、まだどの端末も共有していないものを共有する（アプリを開いたとき）
    func shareSavedTranslations() async {
        guard let folder = await sharedTranslations() else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(at: translationsDirectory, includingPropertiesForKeys: nil)) ?? []
        let saved = urls.compactMap { url -> (String, SavedTranslation)? in
            let id = url.deletingPathExtension().lastPathComponent
            return localTranslation(id).map { (id, $0) }
        }
        _ = await folder.within(120) { folder -> Bool? in
            folder.removeExpired()
            let shared = folder.sharedIDs()
            for (id, entry) in saved where !shared.contains(id) { folder.publish(entry, id: id) }
            return true
        }
    }

    /// この端末の訳とほかの端末の訳から使うものを決め、この端末の保存と共有フォルダの両方に反映する
    private func settledTranslation(_ key: String) async -> SavedTranslation? {
        let id = Self.translationID(key)
        guard let folder = await sharedTranslations() else { return localTranslation(id) }
        // もう訳があれば、通信が悪いときに待たせない。なければ、訳し直さずに済むよう少し長く待つ
        let shared = await folder.within(localTranslation(id) == nil ? 5 : 1) { $0.load(id) }
        // 待っている間に保存されたものも含めて選ぶ
        let local = localTranslation(id)
        let winner = SavedTranslation.winner(local, shared)
        if let winner, winner != local { write(winner, id: id) }
        if let winner, winner != shared { _ = await folder.within(2) { $0.publish(winner, id: id); return true } }
        return winner
    }

    private func localTranslation(_ id: String) -> SavedTranslation? {
        let url = translationURL(id)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(SavedTranslation.self, from: data) else { return nil }
        guard !entry.isExpired else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entry
    }

    private func write(_ entry: SavedTranslation, id: String) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let url = translationURL(id)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// 二度と読まれない翻訳を消す（アプリを開いてから最初に保存するときに 1 回だけ）。
    /// - 以前の方式で保存したもの（Lyrics/Translations）：行の順番だけで対応付けていて、新しい方式では読めない
    /// - 期限を過ぎたもの：頼み方が変わると鍵も変わり、古い鍵のファイルは読まれないまま残るため
    private func sweepTranslations() {
        guard !sweptTranslations else { return }
        sweptTranslations = true
        let files = FileManager.default
        try? files.removeItem(at: directory.appendingPathComponent("Translations", isDirectory: true))
        let saved = (try? files.contentsOfDirectory(at: translationsDirectory,
                                                    includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in saved {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > SavedTranslation.lifetime { try? files.removeItem(at: url) }
        }
    }
    private var sweptTranslations = false

    /// 翻訳は歌詞とは別のフォルダに置く（「保存した歌詞」の曲数に数えないため）
    private var translationsDirectory: URL {
        directory.appendingPathComponent("TranslationsByLine", isDirectory: true)
    }

    /// 保存するファイルの名前。どの端末でも同じになる
    private static func translationID(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).hexString
    }

    private func translationURL(_ id: String) -> URL {
        translationsDirectory.appendingPathComponent(id).appendingPathExtension("json")
    }

    func remove(_ key: String) {
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    /// 保存してある歌詞の曲数と、翻訳を含めた合計サイズ（バイト）
    func usage() -> (count: Int, bytes: Int) {
        func files(in folder: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]))
                ?? []).filter { $0.pathExtension == "json" }
        }
        let lyrics = files(in: directory)
        let translations = files(in: translationsDirectory)
        let bytes = (lyrics + translations).reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (lyrics.count, bytes)
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
