#if DEBUG
import SwiftUI

/// 開発用：スピーカーなしで歌詞の画面（取得・翻訳）を確かめる。
/// 起動引数 `-SonomiLyricsPreview "曲名|アーティスト|アルバム|秒数|曲ID"` を付けて起動すると、その曲の歌詞を表示する。
/// リリースビルドには含まれない
struct LyricsPreviewRequest: Identifiable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    /// Apple Music の曲 ID（5 番目に書く。省略できる）
    var songID: String?
    var query: SongQuery {
        SongQuery(title: title, artist: artist, album: album, duration: duration, catalogSongID: songID)
    }
    var id: String { "\(title)|\(artist)|\(songID ?? album)" }

    /// 歌詞を時間どおりに進める時計の起点（-SonomiLyricsPreviewStart <秒> で、その位置から進める）
    @MainActor static var clockStart: Date?

    /// 歌詞をその位置で止めて見せる（-SonomiLyricsPreviewHold <秒>。画面写真と見比べるため）
    @MainActor static var heldAt: Double? {
        UserDefaults.standard.object(forKey: "SonomiLyricsPreviewHold") == nil
            ? nil : UserDefaults.standard.double(forKey: "SonomiLyricsPreviewHold")
    }

    /// 本物の再生画面の中に歌詞を出す（-SonomiLyricsPreviewPlayer YES）
    static var usesPlayer: Bool { UserDefaults.standard.bool(forKey: "SonomiLyricsPreviewPlayer") }

    static var fromLaunchArguments: LyricsPreviewRequest? {
        guard let value = UserDefaults.standard.string(forKey: "SonomiLyricsPreview") else { return nil }
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        return LyricsPreviewRequest(title: parts[0], artist: parts[1], album: parts.count > 2 ? parts[2] : "",
                                    duration: parts.count > 3 ? Double(parts[3]) ?? 0 : 0,
                                    songID: parts.count > 4 ? parts[4] : nil)
    }
}

struct LyricsPreviewView: View {
    let request: LyricsPreviewRequest
    @Environment(SonosStore.self) private var store
    /// -SonomiLyricsPreviewArtwork YES で、歌詞ではなくジャケットの画面にする（動くジャケットを確かめるため）
    @State private var panel: NowPlayingView.Panel =
        UserDefaults.standard.bool(forKey: "SonomiLyricsPreviewArtwork") ? .none : .lyrics

    @ViewBuilder var body: some View {
        if LyricsPreviewRequest.usesPlayer {
            NowPlayingView(panel: $panel).task {
                // 再生中の曲の歌詞が先に読み込まれるのを待ってから、差し替える
                try? await Task.sleep(for: .seconds(4))
                store.lyrics.load(request.query)
            }
        } else {
            standalone
        }
    }

    private var standalone: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(request.title) — \(request.artist)")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.top, 12)
            if request.title == "demo" {
                // 単語単位の表示を確かめるための、作り物の歌詞（実在の曲ではない）
                SyncedLyricsView(lines: Self.demoLines)
                    .padding(.horizontal, 24)
            } else {
                LyricsPanel()
                    .padding(.horizontal, 24)
            }
        }
        .background(Theme.ink.ignoresSafeArea())
        .task {
            if request.title == "demo" { LyricsPreviewRequest.clockStart = Date() }
            if UserDefaults.standard.object(forKey: "SonomiLyricsPreviewStart") != nil {
                let offset = UserDefaults.standard.double(forKey: "SonomiLyricsPreviewStart")
                LyricsPreviewRequest.clockStart = Date().addingTimeInterval(-offset)
            }
            if UserDefaults.standard.bool(forKey: "SonomiPrintTranslation") { printTranslation() }
            if UserDefaults.standard.bool(forKey: "SonomiPrintLyrics") { printLookup() }
            store.lyrics.load(request.query)
            // -SonomiLyricsPreviewSwitch "曲名|アーティスト|アルバム|秒数@待つ秒数"：その秒数のあとで別の曲に切り替える
            // （曲を変えたときの翻訳の扱いを確かめるため）
            if let value = UserDefaults.standard.string(forKey: "SonomiLyricsPreviewSwitch"),
               let at = value.lastIndex(of: "@"), let wait = Double(value[value.index(after: at)...]) {
                let parts = value[..<at].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                try? await Task.sleep(for: .seconds(wait))
                print("[Preview] switching to \(parts[0])")
                store.lyrics.load(SongQuery(title: parts[0], artist: parts.count > 1 ? parts[1] : "",
                                            album: parts.count > 2 ? parts[2] : "",
                                            duration: parts.count > 3 ? Double(parts[3]) ?? 0 : 0))
            }
        }
    }
}
extension LyricsPreviewView {
    /// 開発用：-SonomiPrintTranslation YES で、歌詞を訳して原文と並べてコンソールに出す（端末に保存した訳は使わず、保存もしない）。
    /// -SonomiTranslationModel "モデル名:考える深さ"（例: "gemini-3.8-flash:low"）で、使うモデルを指定して比べられる
    func printTranslation() {
        Task { @MainActor in
            // 何度も比べるので、歌詞は 1 回だけ取って保存しておく
            let cacheKey = "preview|\(request.id)"
            var found = await LyricsDiskCache.shared.load(cacheKey)
            if found == nil {
                found = await LyricsService.lookup(request.query)
                if let found, found.0.isSynced {
                    await LyricsDiskCache.shared.save(cacheKey, state: found.0, source: found.1)
                }
            }
            guard let (state, source) = found, case .synced(let lines) = state, let key = TranslationSettings.apiKey else {
                print("[Translation] lyrics or API key unavailable: \(request.title) state=\(String(describing: found?.0).prefix(60)) hasKey=\(TranslationSettings.apiKey != nil)"); return
            }
            var engine = LyricsTranslationEngine(best: GeminiModel.best(apiKey: key), backups: GeminiModel.fast(apiKey: key))
            if let forced = UserDefaults.standard.string(forKey: "SonomiTranslationModel") {
                let parts = forced.split(separator: ":").map(String.init)
                engine = LyricsTranslationEngine(best: [GeminiModel(choice: .named(parts[0]),
                                      thinking: parts.count > 1 ? .init(rawValue: parts[1]) ?? .low : .low,
                                      apiKey: key, timeout: 120)])
            }
            let sheet = LyricSheet(title: request.title, artist: request.artist, lyrics: lines)
            let language = TranslationSettings.targetLanguage
            print("[Translation] \(request.title) (\(source?.rawValue ?? "-")) → \(language),",
                  "\(sheet.lines.count) lines, \(sheet.linesToTranslate.count) to translate,",
                  "needed: \(LyricsLanguage.needsTranslation(sheet.texts, to: language))")
            do {
                var results: [LyricsTranslationEngine.Translation] = []
                for try await result in engine.translations(of: sheet, to: language, patience: .seconds(30)) {
                    print("[Translation] got \(result.model) best=\(result.isBest)")
                    results.append(result)
                }
                guard let result = results.last else { return }
                for line in sheet.lines {
                    let note = line.repeatOf.map { " = \($0)" } ?? ""
                    print("[Translation] \(line.id)\(note). \(line.text)\n[Translation]     \(result.lines[line.id] ?? "—")")
                }
                print("[Translation] done: \(result.model) best=\(result.isBest)")
            } catch {
                print("[Translation] failed: \(error.localizedDescription)")
            }
        }
    }

    /// 開発用：-SonomiPrintLyrics YES で、保存した歌詞を使わずに歌詞を探し、取得元と最初・最後の行をコンソールに出す
    func printLookup() {
        Task { @MainActor in
            let (state, source) = await LyricsService.lookup(request.query)
            guard case .synced(let lines) = state, let first = lines.first(where: { !$0.isInterlude }),
                  let last = lines.last else {
                print("[Lookup] \(request.title): \(state) \(source?.rawValue ?? "-")"); return
            }
            print(String(format: "[Lookup] %@: %@ first %.2f last %.2f %@", request.title, source?.rawValue ?? "-",
                         first.time, last.time, last.text))
        }
    }

    /// 単語ごとに時間を割り振った、確認用の歌詞（2 行目のあとに長い間奏を入れ、「•••」の出入りも確かめられるようにする）
    static var demoLines: [LyricLine] {
        let phrases: [[String]] = [
            ["Testing ", "the ", "karaoke ", "sweep ", "across ", "every ", "word"],
            ["こ", "れ", "は", "歌", "詞", "の", "表", "示", "の", "テ", "ス", "ト"],
            ["Slow ", "words ", "glide ", "smoothly"],
            ["ゆっくり ", "なめらかに ", "塗られて ", "いく"],
        ]
        var lines: [LyricLine] = []
        var time = 1.0
        for (index, phrase) in phrases.enumerated() {
            let step = index >= 2 ? 1.2 : 0.45
            let start = time
            let words = phrase.map { text -> LyricWord in
                defer { time += step }
                return LyricWord(start: time, end: time + step * 0.9, text: text)
            }
            lines.append(LyricLine(id: index, time: start, text: phrase.joined(), endTime: time, words: words))
            time += index == 1 ? 6 : 0.8
        }
        return LyricLine.finalize(lines)
    }
}
#endif
