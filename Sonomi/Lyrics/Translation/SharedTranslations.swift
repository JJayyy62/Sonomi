import Foundation

/// 保存した 1 曲分の翻訳
struct SavedTranslation: Codable, Equatable, Sendable {
    var translation: LyricsTranslationEngine.Translation
    var savedAt: Date
    /// 「翻訳をやり直す」のたびに 1 増える（以前の保存には無い）
    var revision: Int?

    /// 訳し直すと無料枠の回数を使うので長めに。それでも、新しいモデルの訳に替わるよう、いつかは訳し直す
    static let lifetime: TimeInterval = 90 * 24 * 60 * 60
    /// 予備のモデルで訳したもの、訳せない行があったものは、早めに訳し直す
    static let provisionalLifetime: TimeInterval = 3 * 24 * 60 * 60

    var isExpired: Bool {
        Date().timeIntervalSince(savedAt) >= (translation.isBest ? Self.lifetime : Self.provisionalLifetime)
    }

    /// 同じ曲の訳が複数あるとき、こちらを使うか。どの端末でも同じ訳を選ぶよう、訳の中身だけで決める。
    /// やり直した訳 → 良いモデルの訳 → 先に作った訳（あとから来た訳で、見慣れた訳が変わらないように）の順
    func wins(over other: SavedTranslation) -> Bool {
        if (revision ?? 0) != (other.revision ?? 0) { return (revision ?? 0) > (other.revision ?? 0) }
        if translation.isBest != other.translation.isBest { return translation.isBest }
        return savedAt < other.savedAt
    }

    static func winner(_ a: SavedTranslation?, _ b: SavedTranslation?) -> SavedTranslation? {
        guard let a, let b else { return a ?? b }
        return b.wins(over: a) ? b : a
    }
}

/// 端末どうしで翻訳を共有するフォルダ（利用者が選んだ iCloud Drive のフォルダ）。
///
/// 1 曲を「曲の鍵.端末.json」に分け、どの端末も自分のファイルだけを書く。
/// 同じファイルを 2 台が書くと、iCloud が競合のコピーを作ってしまうため。
/// 読み書きは iCloud からのダウンロードを待つことがあるので、`within` で時間を区切って呼ぶ
struct SharedTranslationFolder: Sendable {
    static let folderName = "Sonomi Translations"

    let directory: URL
    let device: String

    /// `chosen`：利用者が選んだフォルダ。2 台目で、中に作ったフォルダのほうを選んでも同じ場所になる
    init(chosen: URL, device: String) {
        directory = chosen.lastPathComponent == Self.folderName
            ? chosen : chosen.appendingPathComponent(Self.folderName, isDirectory: true)
        self.device = device
    }

    /// すべての端末の訳のうち、使うもの
    func load(_ id: String) -> SavedTranslation? {
        files().filter { $0.lastPathComponent.hasPrefix(id + ".") }
            .compactMap(read).filter { !$0.isExpired }
            .reduce(nil) { SavedTranslation.winner($0, $1) }
    }

    func publish(_ entry: SavedTranslation, id: String) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(id).\(device).json")
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: nil) {
            try? data.write(to: $0, options: .atomic)
        }
    }

    /// この端末が書いた、期限切れの訳を消す（ほかの端末のファイルには触らない）
    func removeExpired() {
        for url in files() where url.lastPathComponent.hasSuffix(".\(device).json") && read(url)?.isExpired == true {
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: nil) {
                try? FileManager.default.removeItem(at: $0)
            }
        }
    }

    private func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    /// まだダウンロードしていないファイルは、ダウンロードしてから読む
    private func read(_ url: URL) -> SavedTranslation? {
        var entry: SavedTranslation?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) {
            entry = (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(SavedTranslation.self, from: $0) }
        }
        return entry
    }

    /// 処理をほかのスレッドで行い、`seconds` 秒で終わらなければ nil を返す（通信が悪くても翻訳を待たせない）
    func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable (Self) -> T?) async -> T? {
        let (results, continuation) = AsyncStream.makeStream(of: T?.self)
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.yield(work(self))
            continuation.finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.finish() }
        for await result in results { return result }
        return nil
    }
}

/// 翻訳を共有するフォルダの設定
enum TranslationSharing {
    private static let bookmarkKey = "sharedTranslations.bookmark"
    static let nameKey = "sharedTranslations.name"
    private static let deviceKey = "sharedTranslations.device"

    /// フォルダを選んであるか
    static var isOn: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    /// 選んだフォルダ。見つからない・開けないときは nil
    static var folder: SharedTranslationFolder? { access.folder() }

    /// - Returns: iCloud Drive の中のフォルダか
    static func choose(_ url: URL) throws -> Bool {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData()
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        // 一番上のフォルダは、ファイル名のままだと「com~apple~CloudDocs」のような内部の名前になる
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
        UserDefaults.standard.set(name, forKey: nameKey)
        access.reset()
        return (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false
    }

    /// 共有をやめる。フォルダの中の訳は消さない（ほかの端末が使っているため）
    static func stop() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
        access.reset()
    }

    /// ファイル名に付ける、この端末の番号（端末の名前は使わない）
    private static var device: String {
        if let saved = UserDefaults.standard.string(forKey: deviceKey) { return saved }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: deviceKey)
        return new
    }

    private static let access = Access()

    /// 開いたフォルダを、使い終わるまで開いたままにしておく
    private final class Access: @unchecked Sendable {
        private let lock = NSLock()
        private var opened: (url: URL, folder: SharedTranslationFolder)?

        func folder() -> SharedTranslationFolder? {
            lock.withLock {
                if let opened { return opened.folder }
                guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
                var isStale = false
                guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale),
                      url.startAccessingSecurityScopedResource() else { return nil }
                if isStale, let renewed = try? url.bookmarkData() {
                    UserDefaults.standard.set(renewed, forKey: bookmarkKey)
                }
                let folder = SharedTranslationFolder(chosen: url, device: device)
                opened = (url, folder)
                return folder
            }
        }

        func reset() {
            lock.withLock {
                opened?.url.stopAccessingSecurityScopedResource()
                opened = nil
            }
        }
    }
}
