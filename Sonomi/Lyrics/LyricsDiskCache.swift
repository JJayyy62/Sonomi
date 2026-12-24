import CryptoKit
import Foundation

/// 歌詞を端末（Library/Caches/Lyrics）に保存して、アプリを開き直しても通信なしで表示できるようにする。
///
/// - 見つかった歌詞と「インストゥルメンタル」は 30 日、「見つからなかった」は 1 日で期限切れにする
///   （あとから歌詞が追加・改善されたときに取り直せるように）
/// - 歌詞の翻訳も、翻訳先の言語ごとに 30 日保存する（同じ曲を毎回訳し直さないため）。
///   予備のモデルで訳したものは 3 日
/// - Caches フォルダなので、端末の空きが少ないときは iOS が消すことがある
actor LyricsDiskCache {
    static let shared = LyricsDiskCache()

    private static let foundLifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let missLifetime: TimeInterval = 24 * 60 * 60
    /// 予備のモデルで訳した翻訳など、もっと良くできる見込みのあるもの
    private static let provisionalTranslationLifetime: TimeInterval = 3 * 24 * 60 * 60
    /// lrc.red を Apple Music より優先するようにした日時（2026-12-12 00:00 JST）
    private static let lrcRedFirstSince = Date(timeIntervalSince1970: 1_797_001_200)
    /// PetitLyrics を KuGou などより優先するようにした日時（2026-12-23 21:44 JST）
    private static let petitLyricsRaisedSince = Date(timeIntervalSince1970: 1_798_029_858)
    /// PetitLyrics の方が優先される取得元
    private static let belowPetitLyrics: Set<LyricsSource> = [
        .liriqoKuGou, .liriqoLRCLIB, .liriqoYouTubeMusic, .liriqoLyricFind,
    ]

    /// 保存の鍵を版ごとに分けた日時（2026-12-25 00:00 JST）。それより前に保存した歌詞は、もう読まれない
    private static let keyedByVersionSince = Date(timeIntervalSince1970: 1_798_124_400)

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
    }

    private let directory: URL

    /// `directory`：保存する場所（テストで別の場所を使うため）
    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Lyrics", isDirectory: true)) {
        self.directory = directory
    }

    private func fileURL(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).hexString
        return directory.appendingPathComponent(hash).appendingPathExtension("json")
    }

    /// 保存してある歌詞。なければ、または期限切れなら nil
    func load(_ key: String) -> (LyricsStore.State, LyricsSource?)? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        let lifetime = entry.kind == .notFound ? Self.missLifetime : Self.foundLifetime
        guard Date().timeIntervalSince(entry.savedAt) < lifetime,
              entry.kind != .notFound || entry.checkedAll == true,
              // lrc.red を Apple Music より優先するようにしたので（2026-12-12）、それより前に保存した
              // Apple Music の歌詞は探し直す（lrc.red にもあれば lrc.red に変わる）
              entry.source != .liriqoAppleMusic || entry.savedAt >= Self.lrcRedFirstSince,
              // 同じく、PetitLyrics を上げる前に保存した、それより下の取得元の歌詞と時刻なしの歌詞も探し直す
              entry.savedAt >= Self.petitLyricsRaisedSince
                || (entry.kind != .plain && entry.source.map(Self.belowPetitLyrics.contains) != true) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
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
            if modified < Self.keyedByVersionSince || Date().timeIntervalSince(modified) > Self.foundLifetime {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
    private var sweptLyrics = false

    // MARK: 翻訳

    private struct TranslationEntry: Codable {
        var translation: LyricsTranslationEngine.Translation
        var savedAt: Date
    }

    /// 保存してある翻訳。なければ、または期限切れなら nil。
    /// 鍵（`LyricsTranslationEngine.cacheKey`）に頼み方の指紋が入っているので、以前の方式の訳は見つからない
    func loadTranslation(_ key: String) -> LyricsTranslationEngine.Translation? {
        let url = translationURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(TranslationEntry.self, from: data) else { return nil }
        // 予備のモデルで訳したもの、訳せない行があったものは、早めに訳し直す
        let lifetime = entry.translation.isBest ? Self.foundLifetime : Self.provisionalTranslationLifetime
        guard Date().timeIntervalSince(entry.savedAt) < lifetime else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entry.translation
    }

    func saveTranslation(_ key: String, _ translation: LyricsTranslationEngine.Translation) {
        guard let data = try? JSONEncoder().encode(TranslationEntry(translation: translation, savedAt: Date()))
        else { return }
        sweepTranslations()
        let url = translationURL(for: key)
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
            if let modified, Date().timeIntervalSince(modified) > Self.foundLifetime { try? files.removeItem(at: url) }
        }
    }
    private var sweptTranslations = false

    /// 翻訳は歌詞とは別のフォルダに置く（「保存した歌詞」の曲数に数えないため）
    private var translationsDirectory: URL {
        directory.appendingPathComponent("TranslationsByLine", isDirectory: true)
    }

    private func translationURL(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).hexString
        return translationsDirectory.appendingPathComponent(hash).appendingPathExtension("json")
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
