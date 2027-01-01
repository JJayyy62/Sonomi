import CryptoKit
import ImageIO
import SwiftUI
import UIKit

// MARK: - Image loading

/// アートワークの URL を、保存の鍵と、取れる大きさの URL に分ける。
///
/// - Apple（mzstatic）の画像は URL の大きさの部分だけが違うので、どの大きさでも同じ鍵にし、
///   小（600×600）と大（1200×1200）の 2 つの大きさを取れるようにする
/// - Sonos スピーカーの画像（`/getaa?u=曲の URI`）は、スピーカーの IP アドレスではなく曲の URI を鍵にする。
///   ラジオ・ストリームは番組ごとに画像が変わるので保存しない
/// - それ以外の https の画像は URL を鍵にした 1 枚として保存する。http の画像は保存しない
struct ArtworkSource: Sendable {
    enum Tier: String, Sendable { case small, large, single }

    static let smallPixels: CGFloat = 600
    static let largePixels: CGFloat = 1200

    /// 保存の鍵
    let key: String
    /// 大きさごとの URL（Apple は small と large、それ以外は single だけ）
    let variants: [Tier: URL]
    /// 端末に保存してよいか
    let storable: Bool

    init(url: URL) {
        let last = url.lastPathComponent
        if url.host?.contains("mzstatic.com") == true,
           let match = last.firstMatch(of: /^\d+x\d+([a-z]{0,3})\.(jpg|jpeg|png|webp)$/) {
            let base = url.deletingLastPathComponent()
            let suffix = String(match.1), ext = String(match.2)
            func sized(_ pixels: CGFloat) -> URL {
                base.appendingPathComponent("\(Int(pixels))x\(Int(pixels))\(suffix).\(ext)")
            }
            // 同じ画像が is1-ssl〜is5-ssl などの別のホストから配られるので、鍵にはホスト名を入れない
            key = "apple|\(base.path)|\(suffix).\(ext)"
            variants = [.small: sized(Self.smallPixels), .large: sized(Self.largePixels)]
            storable = true
            return
        }
        if url.path == "/getaa",
           let uri = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value,
           !uri.isEmpty {
            let streams = ["x-sonosapi-stream:", "x-sonosapi-radio:", "x-sonosapi-hls:", "x-rincon-mp3radio:",
                           "x-rincon-stream:", "aac:", "hls-radio:"]
            // 曲の URI の後ろの ?sid=…&flags=… は、同じ曲でもキューと再生中で違うことがあるので鍵に入れない
            key = "getaa|\(uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri)"
            variants = [.single: url]
            storable = !streams.contains { uri.lowercased().hasPrefix($0) }
            return
        }
        key = url.absoluteString
        variants = [.single: url]
        storable = url.scheme == "https"
    }

    /// 必要な大きさ（ピクセル）に使う大きさ：小で足りれば小、それより大きければ大
    func tier(for pixels: CGFloat) -> Tier {
        guard variants[.single] == nil else { return .single }
        return pixels <= Self.smallPixels ? .small : .large
    }

    func diskKey(_ tier: Tier) -> String { "\(key)|\(tier.rawValue)" }

    /// 解析済みの URL。アートワークの表示は画面を作るたびに鍵を引くので、正規表現と URL の分解を毎回しない
    private static let lock = NSLock()
    nonisolated(unsafe) private static var parsed: [URL: ArtworkSource] = [:]

    /// `init(url:)` と同じ結果を、同じ URL には覚えておいたものを返す
    static func of(_ url: URL) -> ArtworkSource {
        if let cached = lock.withLock({ parsed[url] }) { return cached }
        let source = ArtworkSource(url: url)
        lock.withLock {
            if parsed.count >= 2000 { parsed.removeAll(keepingCapacity: true) }
            parsed[url] = source
        }
        return source
    }
}

/// アートワークを読み込む。
///
/// - 端末には、取ってきた画像をそのまま保存する（Apple は小と大の 2 つまで。`ArtworkDiskCache`）
/// - 表示には、画面に出す大きさまで縮めて展開した画像を使い、メモリにはそれだけを置く
///   （1200×1200 をそのまま展開すると 1 枚 5.8MB になるため）
/// - 必要な大きさ以上で一番小さい保存済みの画像を使う。小が要るときに大しか無ければ、大を縮めて使い、取りに行かない
actor ImageLoader {
    static let shared = ImageLoader()

    /// 展開した画像（鍵は「画像の鍵|大きさの種類|ピクセル」）。画面を作ったその場で同期的に引けるよう、
    /// actor の外からも読む（NSCache はスレッドをまたいで使える）
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 120 * 1024 * 1024
        return cache
    }()
    /// 画像の鍵ごとに、メモリに置いた大きさ（ピクセル）。どの大きさが引けるかを探すのに使う
    nonisolated(unsafe) private static var memorySizes: [String: Set<Int>] = [:]
    private static let memoryLock = NSLock()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    func removeAll() {
        Self.cache.removeAllObjects()
        Self.memoryLock.withLock { Self.memorySizes.removeAll() }
        ArtworkDiskCache.removeAll()
    }

    /// メモリにある、この画像の展開済みのもの（通信も読み込みもせず、すぐ返す）。
    /// `pixels` 以上で一番小さいもの、無ければ一番大きいもの
    nonisolated static func memoryImage(for url: URL, pixels: CGFloat) -> UIImage? {
        let source = ArtworkSource.of(url)
        let sizes = memoryLock.withLock { memorySizes[source.key] ?? [] }.sorted()
        let ordered = sizes.filter { CGFloat($0) >= pixels } + sizes.filter { CGFloat($0) < pixels }.reversed()
        for size in ordered {
            for tier in [ArtworkSource.Tier.single, .large, .small] {
                if let image = cache.object(forKey: "\(source.key)|\(tier.rawValue)|\(size)" as NSString) { return image }
            }
        }
        return nil
    }

    /// メモリに置く単位（100 ピクセルごとに切り上げ）
    private static func bucket(_ pixels: CGFloat) -> CGFloat {
        max(100, (pixels / 100).rounded(.up) * 100)
    }

    /// `pixels`（縦横の大きさ、ピクセル）で表示する画像。必要なら取ってくる
    func image(for url: URL, pixels: CGFloat = ArtworkSource.largePixels) async -> UIImage? {
        let source = ArtworkSource.of(url)
        let tier = source.tier(for: pixels)
        let size = Self.bucket(pixels)
        let memoryKey = "\(source.key)|\(tier.rawValue)|\(Int(size))" as NSString
        if let cached = Self.cache.object(forKey: memoryKey) { return cached }
        if let task = inflight[memoryKey as String] { return await task.value }

        // ファイルの読み書きと画像の展開で ImageLoader を止めないよう、別のタスクで行う
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            // 小が要るときは、保存済みの大を縮めて使ってもよい
            let usable: [ArtworkSource.Tier] = tier == .small ? [.small, .large] : [tier]
            if let image = Self.saved(source, tiers: usable, size: size) { return image }
            // 端末に保存する画像は、URLCache にも二重に残さない
            let session = source.storable ? HTTP.uncached : URLSession.shared
            guard let remote = source.variants[tier],
                  let (data, response) = try? await session.data(from: remote),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                  let image = ImageDecoding.downsample(data, to: size) else {
                // 取り直せなければ、期限の切れた画像を使う（何も出ないよりよい）
                return Self.saved(source, tiers: usable, size: size, allowingExpired: true)
            }
            if source.storable { ArtworkDiskCache.save(data, key: source.diskKey(tier)) }
            return image
        }
        inflight[memoryKey as String] = task
        let image = await task.value
        inflight[memoryKey as String] = nil
        if let image { Self.store(image, key: source.key, size: size, memoryKey: memoryKey) }
        return image
    }

    /// 端末に保存してある画像
    private static func saved(_ source: ArtworkSource, tiers: [ArtworkSource.Tier], size: CGFloat,
                              allowingExpired: Bool = false) -> UIImage? {
        guard source.storable else { return nil }
        for tier in tiers {
            if let data = ArtworkDiskCache.load(source.diskKey(tier), allowingExpired: allowingExpired),
               let image = ImageDecoding.downsample(data, to: size) { return image }
        }
        return nil
    }

    /// 通信せずにすぐ出せる画像（メモリか端末にある、必要より小さいものや、期限の切れたものも含む）。
    /// 大が要る画面で、大を取ってくるまでのあいだ小を出しておくのに使う
    func cachedImage(for url: URL, pixels: CGFloat) async -> UIImage? {
        let source = ArtworkSource.of(url)
        let size = Self.bucket(pixels)
        let tiers: [ArtworkSource.Tier] = source.variants[.single] != nil ? [.single] : [.large, .small]
        if let cached = Self.memoryImage(for: url, pixels: pixels) { return cached }
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            Self.saved(source, tiers: tiers, size: size, allowingExpired: true)
        }
        return await task.value
    }

    private static func store(_ image: UIImage, key: String, size: CGFloat, memoryKey: NSString) {
        let pixels = (image.size.width * image.scale) * (image.size.height * image.scale)
        cache.setObject(image, forKey: memoryKey, cost: Int(pixels) * 4)
        memoryLock.withLock { _ = memorySizes[key, default: []].insert(Int(size)) }
    }
}

enum ImageDecoding {
    /// 画像を、長い辺が `pixels` 以下になるよう縮めて展開する（元が小さければそのまま）
    static func downsample(_ data: Data, to pixels: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

// MARK: - Disk cache

/// アートワークを端末（Library/Caches/ArtworkCache）に保存して、アプリを開き直しても通信せずに表示する。
///
/// - 何を保存するか・鍵は `ArtworkSource` が決める（Apple は小と大、Sonos の画像は曲の URI ごと）
/// - 画像の中身は、中身の SHA-256 を名前にして 1 つだけ置き（`blobs`）、鍵ごとにどの中身かを指す小さな
///   ファイルを置く（`keys`）。Sonos の画像は曲ごとの鍵なので、同じアルバムの曲が同じジャケットを
///   何曲分取ってきても、端末には 1 枚だけ残る
/// - 30 日で期限切れにする（URL が同じまま画像が差し替わることへの備え）。取り直せるまでは消さずに代わりに使う
/// - 画像の合計が 200MB を超えたら、最後に使った日時が古いものから 150MB まで消す
/// - Caches フォルダなので、端末の空きが少ないときは iOS が消すことがある
enum ArtworkDiskCache {
    private static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let maxBytes = 200 * 1024 * 1024
    private static let trimmedBytes = 150 * 1024 * 1024
    /// 何回保存するごとに合計サイズを確かめるか
    private static let trimInterval = 25
    nonisolated(unsafe) private static var savesSinceTrim = 0
    private static let lock = NSLock()

    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // 以前の保存先（URL ごと・鍵ごとに画像をそのまま置いていた）は使わないので消す
        for legacy in ["Artwork", "Artwork2"] {
            try? FileManager.default.removeItem(at: base.appendingPathComponent(legacy, isDirectory: true))
        }
        return base.appendingPathComponent("ArtworkCache", isDirectory: true)
    }()
    private static var blobs: URL { directory.appendingPathComponent("blobs", isDirectory: true) }
    private static var keys: URL { directory.appendingPathComponent("keys", isDirectory: true) }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).hexString
    }

    static func keyFile(_ key: String) -> URL {
        keys.appendingPathComponent(sha256(Data(key.utf8)))
    }

    /// - Parameter allowingExpired: 期限の切れたものも返すか
    static func load(_ key: String, allowingExpired: Bool = false, now: Date = Date()) -> Data? {
        let pointer = keyFile(key)
        guard let created = (try? pointer.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
              let name = try? String(contentsOf: pointer, encoding: .utf8) else { return nil }
        guard allowingExpired || now.timeIntervalSince(created) < lifetime else { return nil }
        let blob = blobs.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: blob) else {
            // 中身が消されている（古いものから消したとき）
            try? FileManager.default.removeItem(at: pointer)
            return nil
        }
        // 最後に使った日時（古いものから消すときの順番に使う）
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: blob.path)
        return data
    }

    static func save(_ data: Data, key: String) {
        let name = sha256(data)
        let blob = blobs.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: blob.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: blob.path)
        } else {
            try? data.write(to: blob, options: .atomic)
        }
        try? Data(name.utf8).write(to: keyFile(key), options: .atomic)
        lock.lock()
        savesSinceTrim += 1
        let shouldTrim = savesSinceTrim >= trimInterval
        if shouldTrim { savesSinceTrim = 0 }
        lock.unlock()
        if shouldTrim { trim() }
    }

    /// 画像の合計が上限を超えていたら、最後に使った日時が古いものから消す。
    /// 消した画像を指していた鍵は、次に読んだときに消える
    static func trim() {
        let resourceKeys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: resourceKeys)
        else { return }
        var entries = files.compactMap { file -> (url: URL, size: Int, used: Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        entries.sort { $0.used < $1.used }
        for entry in entries where total > trimmedBytes {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// 保存してある画像の合計サイズ（バイト）
    static func usage() -> Int {
        [blobs, keys].reduce(0) { total, folder in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return total + files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Artwork view

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 8
    var placeholderSymbol = "music.note"
    /// アートワークがないときの生成カバーの元になる文字列（曲名・お気に入り名など）
    var seed: String?
    /// 丸く切り抜くとき（レコードのレーベルなど）は頭文字を中央に置く
    var circular = false

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    /// いま出している画像の URL と解像度（ピクセル）。足りていれば読み直さない
    @State private var shownURL: URL?
    @State private var shownPixels: CGFloat = 0
    /// 表示している幅（pt）。画像をこの大きさに縮めて展開する
    @State private var width: CGFloat = 0

    init(url: URL?, cornerRadius: CGFloat = 8, placeholderSymbol: String = "music.note", seed: String? = nil,
         circular: Bool = false) {
        self.url = url
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.seed = seed
        self.circular = circular
        // 再生画面から歌詞・キューへ切り替えるときなど、作られたその場でメモリにある画像を出す
        // （読み込みを待つと、そのあいだ仮のカバーが見えてしまう）
        let initial = url.flatMap { ImageLoader.memoryImage(for: $0, pixels: 0) }
        _image = State(initialValue: initial)
        _shownURL = State(initialValue: initial == nil ? nil : url)
        _shownPixels = State(initialValue: initial.map(Self.pixelSize) ?? 0)
    }

    private static func pixelSize(_ image: UIImage) -> CGFloat {
        max(image.size.width, image.size.height) * image.scale
    }

    private struct LoadKey: Equatable {
        let url: URL?
        let pixels: CGFloat
    }

    /// 必要な大きさ（ピクセル、100 ごとに切り上げ）。幅がまだ分からないうちは小さめにする
    private var pixels: CGFloat {
        let points = width > 0 ? width : 60
        return max(100, (points * displayScale / 100).rounded(.up) * 100)
    }

    /// 画像を出す。別の画像に変わるときだけフェードし、同じ画像の解像度を上げるときはそのまま差し替える
    private func show(_ newImage: UIImage, for url: URL) {
        if shownURL == url || image == nil {
            image = newImage
        } else {
            withAnimation(.easeOut(duration: 0.25)) { image = newImage }
        }
        shownURL = url
        shownPixels = Self.pixelSize(newImage)
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    GeneratedCover(seed: seed, symbol: placeholderSymbol, centered: circular)
                        // 頭文字と模様は飾り。模様が枠の外まで広がるので、読み上げの範囲からも外す
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // 切り抜いても押せる範囲は狭まらないので、見えている形にそろえる
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            .task(id: LoadKey(url: url, pixels: pixels)) {
                guard let url else {
                    image = nil
                    shownURL = nil
                    return
                }
                let pixels = pixels
                // いま出している画像で足りる（大きさが変わるアニメーションの途中など）なら読み直さない
                if shownURL == url, shownPixels >= pixels * 0.9 { return }
                if shownURL != url, let memory = ImageLoader.memoryImage(for: url, pixels: pixels) {
                    show(memory, for: url)
                    if shownPixels >= pixels * 0.9 { return }
                }
                // 大を取ってくるあいだは、保存済みの小（など）を先に出しておく
                if shownURL != url, let quick = await ImageLoader.shared.cachedImage(for: url, pixels: pixels) {
                    guard !Task.isCancelled else { return }
                    show(quick, for: url)
                }
                let loaded = await ImageLoader.shared.image(for: url, pixels: pixels)
                guard !Task.isCancelled else { return }
                if let loaded {
                    show(loaded, for: url)
                } else if shownURL != url {
                    image = nil
                }
            }
    }
}

/// アートワークがない項目用のカバー。名前から色と模様を決めるので、同じ項目はいつも同じ見た目になる
struct GeneratedCover: View {
    let seed: String?
    let symbol: String
    var centered = false

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let hash = Self.stableHash(seed ?? "")
            let hue = Double(hash % 360) / 360
            let hue2 = (hue + 0.08 + Double((hash >> 9) % 18) / 100).truncatingRemainder(dividingBy: 1)
            ZStack {
                LinearGradient(
                    colors: [Color(hue: hue, saturation: 0.55, brightness: 0.42),
                             Color(hue: hue2, saturation: 0.65, brightness: 0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        // 同心円の模様。枠からはみ出す分は切り取り、レイアウトの大きさに影響させない
                        ZStack {
                            ForEach(0..<5, id: \.self) { ring in
                                Circle()
                                    .stroke(.white.opacity(0.07), lineWidth: max(0.5, side * 0.006))
                                    .frame(width: side * (0.5 + CGFloat(ring) * 0.28), height: side * (0.5 + CGFloat(ring) * 0.28))
                                    .offset(x: side * 0.32, y: side * 0.32)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    }
                if let initial = Self.initial(of: seed) {
                    Text(initial)
                        .font(.system(size: side * 0.42, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(centered ? 0 : side * 0.1)
                        .frame(width: geometry.size.width, height: geometry.size.height,
                               alignment: centered ? .center : .topLeading)
                } else {
                    Image(systemName: symbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.32)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// カバーに合わせてカードに敷く色
    static func color(for seed: String) -> Color {
        Color(hue: Double(stableHash(seed) % 360) / 360, saturation: 0.5, brightness: 0.3)
    }

    private static func initial(of seed: String?) -> String? {
        guard let first = seed?.trimmingCharacters(in: .whitespaces).first else { return nil }
        return String(first).uppercased()
    }

    /// 起動ごとに変わらないハッシュ（FNV-1a）
    private static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

// MARK: - Palette for the animated background

struct ArtworkPalette: Equatable {
    var colors: [Color]

    static let fallback = ArtworkPalette(colors: [
        Color(white: 0.22), Color(white: 0.18), Color(white: 0.24),
        Color(white: 0.16), Color(white: 0.20), Color(white: 0.14),
        Color(white: 0.12), Color(white: 0.17), Color(white: 0.11),
    ])

    static func load(from url: URL?) async -> ArtworkPalette {
        // 3×3 の平均色を取るだけなので、小さく展開すれば足りる
        guard let url, let image = await ImageLoader.shared.image(for: url, pixels: 100) else { return .fallback }
        return extract(from: image) ?? .fallback
    }

    /// 画像を3×3ブロックの平均色に縮約して、背景の灯りに使う9色にする
    static func extract(from image: UIImage) -> ArtworkPalette? {
        guard let cgImage = image.cgImage else { return nil }
        let size = 24
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }

        let block = size / 3
        var colors: [Color] = []
        for row in 0..<3 {
            for column in 0..<3 {
                var r = 0.0, g = 0.0, b = 0.0
                for y in (row * block)..<((row + 1) * block) {
                    for x in (column * block)..<((column + 1) * block) {
                        let i = (y * size + x) * 4
                        r += Double(pixels[i]); g += Double(pixels[i + 1]); b += Double(pixels[i + 2])
                    }
                }
                let count = Double(block * block) * 255
                colors.append(adjusted(red: r / count, green: g / count, blue: b / count))
            }
        }
        return ArtworkPalette(colors: colors)
    }

    /// ページやカードに敷く 1 色。9 色の平均を、白い文字と控えめな文字が読める暗さにしたもの
    var pageColor: Color {
        let all = colors.map { Self.components(of: $0) }
        return Self.pageColor((0..<3).map { channel in all.map { $0[channel] }.reduce(0, +) / Double(max(1, all.count)) })
    }

    /// サービスが決めた背景色（`1a2b3c`）を、`pageColor` と同じ暗さにしたもの。読めない値なら nil
    static func pageColor(hex: String?) -> Color? {
        guard let hex, hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return pageColor([16, 8, 0].map { Double((value >> $0) & 0xff) / 255 })
    }

    private static func pageColor(_ rgb: [Double]) -> Color {
        let scale = min(1, 0.32 / max(rgb.max() ?? 1, 0.01))
        return Color(red: rgb[0] * scale, green: rgb[1] * scale, blue: rgb[2] * scale)
    }

    /// 再生画面の背景にかける黒の濃さ（歌詞を表示していないとき）。
    /// 明るいジャケットでは、控えめな文字（`Theme.playerSecondary`）とのコントラスト比が 4.5 に届くまで暗くする
    var playerDimming: Double {
        let background = colors.map { Self.components(of: $0) }
        let opacity = Self.playerTextOpacity
        var dimming = 0.22
        while dimming < 0.6 {
            let readable = background.allSatisfy { rgb in
                let dimmed = rgb.map { $0 * (1 - dimming) }
                let text = dimmed.map { opacity + $0 * (1 - opacity) }
                return (Self.luminance(text) + 0.05) / (Self.luminance(dimmed) + 0.05) >= 4.5
            }
            if readable { break }
            dimming += 0.02
        }
        return dimming
    }

    /// `Theme.playerSecondary` の白の濃さ
    private static let playerTextOpacity = 0.8

    /// 歌詞を表示している間に背景にかける黒の濃さ。
    /// 歌詞の色（`Theme.lyricAccent` のラベンダー）は変えずに、背景の一番明るい色とのコントラスト比が 2.5 に届くまで暗くする
    /// （少なくとも 0.4、多くても 0.8）。灰色や黄色の明るいアートワークでも 0.4 ほどで足りる
    var lyricsDimming: Double {
        let text = Self.luminance(Self.components(of: Theme.lyricAccent))
        let background = colors.map { Self.components(of: $0) }
        var dimming = 0.4
        while dimming < 0.8 {
            let brightest = background.map { rgb in Self.luminance(rgb.map { $0 * (1 - dimming) }) }.max() ?? 0
            if (text + 0.05) / (brightest + 0.05) >= 2.5 { break }
            dimming += 0.02
        }
        return min(dimming, 0.8)
    }

    private static func components(of color: Color) -> [Double] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { min(1, max(0, Double($0))) }
    }

    /// 相対輝度（WCAG）
    private static func luminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// 白い文字が読めるように明るさを抑え、少し彩度を上げる
    private static func adjusted(red: Double, green: Double, blue: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let s = min(1, saturation * 1.2)
        let v = min(0.62, max(0.16, brightness * 0.85))
        return Color(hue: hue, saturation: s, brightness: v)
    }
}

/// 再生画面の背景。アートワークの色でゆっくり動くメッシュグラデーション
struct AnimatedMeshBackground: View {
    let palette: ArtworkPalette
    var animate: Bool
    /// 歌詞を表示している間は、歌詞が読みやすいように暗くする（`ArtworkPalette.lyricsDimming`）
    var dimmedForLyrics = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate || reduceMotion)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            MeshGradient(width: 3, height: 3, points: Self.points(t), colors: palette.colors)
        }
        .overlay(Color.black.opacity(dimmedForLyrics ? palette.lyricsDimming : palette.playerDimming))
        .animation(.easeInOut(duration: 1.2), value: palette)
        .animation(.easeInOut(duration: 0.4), value: dimmedForLyrics)
    }

    private static func points(_ t: Float) -> [SIMD2<Float>] {
        let a = sin(t * 0.35) * 0.14
        let b = cos(t * 0.27) * 0.14
        let c = sin(t * 0.21 + 1.3) * 0.12
        let d = cos(t * 0.31 + 0.7) * 0.10
        return [
            SIMD2(0, 0), SIMD2(0.5 + a, 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + b), SIMD2(0.5 + c, 0.5 + d), SIMD2(1, 0.5 - c),
            SIMD2(0, 1), SIMD2(0.5 - b, 1), SIMD2(1, 1),
        ]
    }
}
