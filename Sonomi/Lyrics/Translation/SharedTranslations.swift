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

/// 端末どうしで翻訳を共有するフォルダ（iCloud の中の、このアプリ専用の場所）。
///
/// 1 曲を「曲の鍵.端末.json」に分け、どの端末も自分のファイルだけを書く。
/// 同じファイルを 2 台が書くと、iCloud が競合のコピーを作ってしまうため。
/// 読み書きは iCloud からのダウンロードを待つことがあるので、`within` で時間を区切って呼ぶ
struct SharedTranslationFolder: Sendable {
    let directory: URL
    /// ファイル名に付ける、この端末の番号
    let device: String

    /// すべての端末の訳のうち、使うもの
    func load(_ id: String) -> SavedTranslation? {
        files().filter { $0.lastPathComponent.hasPrefix(id + ".") }
            .compactMap(read).filter { !$0.isExpired }
            .reduce(nil) { SavedTranslation.winner($0, $1) }
    }

    /// どれかの端末の訳がもうある曲（まだダウンロードしていないものも含む）
    func sharedIDs() -> Set<String> {
        Set(files().compactMap { $0.lastPathComponent.split(separator: ".").first.map(String.init) })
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
            .map(Self.downloaded).filter { $0.pathExtension == "json" }
    }

    /// まだダウンロードしていないファイルは「.名前.icloud」になっていることがある。そのときは、ダウンロードしたあとの場所
    private static func downloaded(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return url }
        return url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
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
        await Self.within(seconds) { work(self) }
    }

    static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () -> T?) async -> T? {
        let (results, continuation) = AsyncStream.makeStream(of: T?.self)
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.yield(work())
            continuation.finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.finish() }
        for await result in results { return result }
        return nil
    }
}

/// 同じ Apple Account の端末どうしで、翻訳を自動で共有する。利用者が選ぶものはない。
///
/// iCloud にサインインしていない端末と、iCloud Drive か Sonomi の iCloud をオフにした端末では共有しない
enum TranslationSharing {
    private static let deviceKey = "sharedTranslations.device"

    /// iCloud を使える端末か
    static var isOn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    /// 共有する場所。iCloud を使えない・すぐに開けないときは nil
    static func folder() async -> SharedTranslationFolder? {
        guard isOn else { return nil }
        let device = device
        // 場所を調べるのは、はじめのうち時間がかかることがある
        return await SharedTranslationFolder.within(3) {
            FileManager.default.url(forUbiquityContainerIdentifier: nil).map {
                SharedTranslationFolder(directory: $0.appendingPathComponent("Translations", isDirectory: true), device: device)
            }
        }
    }

    /// アプリを開いたときに呼ぶ。ほかの端末の訳を受け取り始め、この端末にだけある訳を共有する
    @MainActor static func start() {
        // 利用者が iCloud Drive のフォルダを選んでいたころの設定
        for key in ["sharedTranslations.bookmark", "sharedTranslations.name"] { UserDefaults.standard.removeObject(forKey: key) }
        guard isOn, query == nil else { return }
        // iOS は、探している間だけ、ほかの端末が足したファイルをすぐに知らせてくる。結果は使わない
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE '*.json'", NSMetadataItemFSNameKey)
        query.start()
        self.query = query
        Task { await LyricsDiskCache.shared.shareSavedTranslations() }
    }
    @MainActor private static var query: NSMetadataQuery?

    /// ファイル名に付ける、この端末の番号（端末の名前は使わない）
    private static var device: String {
        if let saved = UserDefaults.standard.string(forKey: deviceKey) { return saved }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: deviceKey)
        return new
    }
}
