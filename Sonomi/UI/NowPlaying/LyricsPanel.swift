import SwiftUI

/// リアルタイム歌詞
struct LyricsPanel: View {
    @Environment(SonosStore.self) private var store

    var body: some View {
        Group {
            switch store.lyrics.state {
            case .idle, .loading:
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .synced(let lines):
                SyncedLyricsView(lines: lines)
            case .plain(let lines):
                PlainLyricsView(lines: lines, source: store.lyrics.source)
            case .instrumental:
                message("インストゥルメンタル", symbol: "music.note")
            case .notFound:
                message("この曲の歌詞は見つかりませんでした", symbol: "quote.bubble")
            case .failed:
                VStack(spacing: 12) {
                    message("歌詞を読み込めませんでした", symbol: "wifi.exclamationmark")
                    Button("再試行") { store.lyrics.retry() }
                        .buttonStyle(.glass)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            store.lyrics.retryTranslationIfFailed()
            keepScreenOn(store.isPlaying)
        }
        // Apple Music と同じく、歌詞を表示して再生している間は画面を暗くしない（一時停止中は通常どおり暗くなる）
        .onChange(of: store.isPlaying) { _, playing in keepScreenOn(playing) }
        .onDisappear { keepScreenOn(false) }
    }

    private func keepScreenOn(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle)
            Text(text).font(.headline)
        }
        .foregroundStyle(Theme.playerSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SyncedLyricsView: View {
    let lines: [LyricLine]
    /// 各行を基準の高さに置き始める時刻（`LyricLine.anchorSwitchTimes`）。歌詞だけで決まるので、
    /// 歌詞が変わったときに 1 回だけ計算する（毎コマ全部の行について計算し直さない）
    private let switches: [Double]
    @Environment(SonosStore.self) private var store

    init(lines: [LyricLine]) {
        self.lines = lines
        switches = LyricLine.anchorSwitchTimes(in: lines)
    }

    var body: some View {
        // 行の動き（`LyricsMotion`）と単語の塗りは再生位置から毎コマ計算するので、なめらかに動くよう毎秒 60 回描く
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !isRunning)) { context in
            let time = position(at: context.date) + store.lyrics.timingOffset
            LyricsScroller(lines: lines,
                           focus: LyricLine.focus(in: lines, at: time, anchorSwitchTimes: switches),
                           anchorSwitchTimes: switches, time: time,
                           source: store.lyrics.source,
                           translationStatus: store.lyrics.translationStatus,
                           playing: isRunning) { line in
                store.seek(to: max(0, line.time - store.lyrics.timingOffset))
            }
        }
    }

    private var isRunning: Bool {
        #if DEBUG
        if LyricsPreviewRequest.heldAt != nil { return false }
        if LyricsPreviewRequest.clockStart != nil { return true }
        #endif
        return store.isPlaying
    }

    private func position(at date: Date) -> Double {
        #if DEBUG
        // 開発用の歌詞の確認画面では、スピーカーの代わりに端末の時計で進める
        if let held = LyricsPreviewRequest.heldAt { return held }
        if let start = LyricsPreviewRequest.clockStart { return date.timeIntervalSince(start) }
        #endif
        return store.position(at: date)
    }
}

/// 歌詞の行の動き（実験的に Apple Music と同じにしたもの）。
///
/// Apple Music の画面録画（2026-12-05、お勉強しといてよ）をコマごとに測ると、次の行へ移るとき
/// - 行はそれぞれ、止まった状態からふわっと動き出して少しだけ行き過ぎて止まる（50% まで 0.15 秒、90% まで 0.31 秒、
///   98% まで 0.40 秒、行き過ぎは 2% ほど）。応答 0.66 秒・減衰 0.78 のばねとほぼ同じ
/// - 上の行から順に、1 行下がるごとに 0.05 秒ずつ遅れて動き出す（波のように流れる）
///
/// スクロールビューでは全部の行が一緒にしか動かないので、行ごとの位置を再生位置から計算して置く。
/// 再生位置だけで決まるので、テンポの速い曲で次の動きが前の動きの途中で始まっても、途切れずにつながる
enum LyricsMotion {
    static let response: Double = 0.66
    static let damping: Double = 0.78
    /// 1 行下がるごとの遅れ（秒）
    static let stagger: Double = 0.05
    /// 遅らせるのは何行先まで（それより下は画面の外）
    static let maxStaggerLines = 8
    /// これだけ経てば動き終わっている（秒）
    static let settleTime: Double = 1.2 + stagger * Double(maxStaggerLines)

    /// 動き出してから `elapsed` 秒後に、どれだけ進んでいるか（0 → 1。少しだけ 1 を超えてから戻る）
    static func progress(_ elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        let omega = 2 * Double.pi / response
        let root = (1 - damping * damping).squareRoot()
        let decay = exp(-damping * omega * elapsed)
        let phase = omega * root * elapsed
        return 1 - decay * (cos(phase) + damping / root * sin(phase))
    }

    /// `index` の行へ移るとき、`line` の行が動き出すまでの遅れ。前の行（`index - 1`）とそれより上の行は遅れない
    static func delay(of line: Int, movingTo index: Int) -> Double {
        Double(min(max(line - (index - 1), 0), maxStaggerLines)) * stagger
    }
}

struct LyricsScroller: View {
    let lines: [LyricLine]
    /// 強調する行（ふつうは 1 行。重なって歌う間は 2 行以上）と、基準の高さに置く行
    let focus: LyricLine.Focus
    /// 各行を基準の高さに置き始める時刻（`LyricLine.anchorSwitchTimes`）
    let anchorSwitchTimes: [Double]
    let time: Double
    let source: LyricsSource?
    var translationStatus: LyricsStore.TranslationStatus = .none
    /// 再生中か（一時停止中は再生位置が進まないので、自動で戻る動きをふつうのアニメーションでする）
    var playing = true
    let onTap: (LyricLine) -> Void

    /// 行の高さ（行の番号 → 高さ）。行を置く位置の計算に使う
    @State private var heights: [Int: CGFloat] = [:]
    @State private var viewportHeight: CGFloat = 0
    /// 指で歌詞を動かしている間の位置（いまの行の代わりに、この位置を画面の基準の高さに置く）。自動で追っている間は nil
    @State private var browsePosition: CGFloat?
    @State private var dragStart: CGFloat?
    @State private var userScrolling = false
    /// 指を離して 3 秒たったら、いまの行へ戻る動き（戻り始めの再生位置と、いまの行の位置との差）
    @State private var resume: (at: Double, from: CGFloat)?
    @State private var resumeTask: Task<Void, Never>?
    /// 3 秒たって、いまの行へ戻る時が来た（戻す処理は、その時点の再生位置で行うため `onChange` でする）
    @State private var resumeDue = false

    @Environment(\.layoutSizes) private var sizes
    private var spacing: CGFloat { sizes.lyricSpacing }
    /// いまの行の上端を置く高さ（歌詞の欄の上端から）。Apple Music と同じく、いまの行の文字の上端が
    /// アートワークの下端から約 71pt 下に来るようにする（歌詞の欄はアートワークの 14pt 下から始まる）。
    /// この高さだと、前の行は最後の 1 行だけが、上端のぼかしの中に薄く見える

    private var translationNote: String? {
        switch translationStatus {
        case .none: return nil
        case .translating: return "翻訳中…（Gemini）"
        case .provided(let provider): return "翻訳: " + provider
        case .translated(_, let model):
            return "翻訳: " + GeminiModel.displayName(model)
        case .failed(let reason): return "翻訳できませんでした: \(reason)"
        }
    }

    /// 基準の高さに置く行
    private var anchorIndex: Int? { focus.anchor }

    /// 行のカラオケの時計。本編は強調している間だけ動かし、強調が終わる時刻までに塗りと浮き上がりを終わらせる
    /// （`KaraokeRenderer.clock`）。強調が終わるのは、ふつうは次の行へ移る時刻。次の行と重なって歌う行は、
    /// 歌い終える時刻（`LyricLine.heldUntil`）。
    /// バックコーラスは、行が送られた後も歌い終わるまで動かす（`KaraokeRenderer.backingClock`）
    private func karaokeClock(for index: Int) -> KaraokeRenderer.LineClock? {
        guard lines.indices.contains(index), index <= focus.latest ?? -1 else { return nil }
        let line = lines[index], isActive = focus.active.contains(index)
        let background = KaraokeRenderer.backingClock(for: line, isActive: isActive, at: time)
        guard isActive else { return background.map { KaraokeRenderer.LineClock(main: nil, background: $0) } }
        let deadline = LyricLine.heldUntil(index, in: lines)
            ?? (index + 1 < lines.count ? LyricLine.switchTime(to: index + 1, in: lines) : nil)
        return KaraokeRenderer.LineClock(
            main: KaraokeRenderer.clock(for: line.words, lineStart: line.time, switchingAt: deadline, at: time),
            background: background)
    }

    /// 強調している行（基準の高さの行からいまの行まで）から何行離れているか（離れるほどぼかす）
    private func distance(of index: Int) -> Int {
        let top = anchorIndex ?? 0, bottom = focus.latest ?? 0
        if index < top { return top - index }
        return max(0, index - bottom)
    }

    /// 各行の上端の位置（歌詞の先頭から）
    private func tops() -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(lines.count)
        var y: CGFloat = 0
        for line in lines {
            result.append(y)
            // 間奏の「•••」は、出入りに合わせて高さを毎コマ連続して変える（測った高さを使うと、
            // 出入りの瞬間に下の行が一気に跳んでカクつく）
            let height = line.isInterlude ? sizes.interludeHeight * interludeVisibility(line.id)
                                          : (heights[line.id] ?? 0)
            y += height + spacing
        }
        return result
    }

    /// 間奏の「•••」の見え具合（0 → 1）。行が移るのと同じばねで、間奏に移るときに広がり、次の行に移るときに縮む
    private func interludeVisibility(_ index: Int) -> CGFloat {
        let shown = LyricsMotion.progress(time - LyricLine.switchTime(to: index, in: lines))
        let hidden = index + 1 < lines.count
            ? LyricsMotion.progress(time - LyricLine.switchTime(to: index + 1, in: lines)) : 0
        return CGFloat(max(0, shown - hidden))
    }

    /// 各行を歌っているときの、表示の位置（歌詞の欄の上端に来る、歌詞の先頭からの位置）。
    /// いまの行を、いつも同じ高さ（`LayoutSizes.lyricTop`）に置く
    private func scrollTargets(tops: [CGFloat]) -> [CGFloat] {
        zip(lines, tops).map { line, top in
            let height = line.isInterlude ? sizes.interludeHeight : (heights[line.id] ?? 0)
            return top - sizes.lyricTop(lineHeight: height, viewport: viewportHeight)
        }
    }

    /// 自動で追っているとき、`line` の行にとっての表示の位置（`scrollTargets`）。
    /// 最近の行の移り変わりそれぞれについて、行ごとに遅れて動き出すばねで、前の行の位置から次の行の位置へ進める
    private func follow(for line: Int, targets: [CGFloat]) -> CGFloat {
        guard let active = anchorIndex, targets.indices.contains(active) else { return targets.first ?? 0 }
        var position = targets[active]
        var index = active
        while index >= 1 {
            let elapsed = time - anchorSwitchTimes[index]
            if elapsed > LyricsMotion.settleTime { break }
            let remaining = 1 - LyricsMotion.progress(elapsed - LyricsMotion.delay(of: line, movingTo: index))
            position -= (targets[index] - targets[index - 1]) * remaining
            index -= 1
        }
        if let resume, time >= resume.at {
            // 指を離したあと、いまの行へ戻る動き（全部の行が一緒に動く）
            position += resume.from * (1 - Self.resumeProgress(time - resume.at))
        }
        return position
    }

    /// いまの行へ戻る動きの進み具合（応答 0.7 秒・減衰 0.9 のばね）
    private static func resumeProgress(_ elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        let omega = 2 * Double.pi / 0.7, damping = 0.9
        let root = (1 - damping * damping).squareRoot()
        let decay = exp(-damping * omega * elapsed)
        return 1 - decay * (cos(omega * root * elapsed) + damping / root * sin(omega * root * elapsed))
    }

    var body: some View {
        let tops = tops()
        let targets = scrollTargets(tops: tops)
        let ready = heights.count >= lines.count && viewportHeight > 0
        ZStack(alignment: .topLeading) {
            ForEach(lines) { line in
                let position = browsePosition ?? follow(for: line.id, targets: targets)
                LyricLineView(
                    line: line,
                    isActive: focus.active.contains(line.id),
                    distance: distance(of: line.id),
                    unblurred: userScrolling,
                    clock: karaokeClock(for: line.id),
                    isBackingActive: focus.active.contains(line.id)
                        || (line.id < (focus.latest ?? 0) && line.isSingingBacking(at: time)),
                    sung: line.id < (focus.latest ?? 0) && !focus.active.contains(line.id),
                    interludeVisibility: line.isInterlude ? interludeVisibility(line.id) : 0,
                    sizes: sizes)
                .equatable()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[line.id] = $0 }
                .offset(y: tops[line.id] - position)
                .onTapGesture { onTap(line) }
            }
            // 歌詞の取得元と翻訳の表示は、行間を空けずにまとめて出す
            if source != nil || translationNote != nil, let last = lines.last {
                VStack(alignment: .leading, spacing: 4) {
                    if let source {
                        LyricsCredit(source: source)
                    }
                    if let note = translationNote {
                        Text(note)
                    }
                    if case .translated = translationStatus {
                        Text("翻訳は AI によるもので、正確でない場合があります。")
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.4))
                .offset(y: tops[last.id] + (heights[last.id] ?? 0) + spacing + 12
                        - (browsePosition ?? follow(for: last.id, targets: targets)))
            }
        }
        .opacity(ready ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .gesture(dragGesture(targets: targets))
        .onChange(of: resumeDue) { _, due in
            guard due else { return }
            resumeDue = false
            resumeToActiveLine()
        }
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: sizes.lyricFadeIn.lowerBound),
                .init(color: .black, location: sizes.lyricFadeIn.upperBound),
                .init(color: .black, location: sizes.lyricFadeStart),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom))
    }

    /// 指で歌詞を上下に動かす。離すと勢いのまま少し流れて止まり、3 秒たつといまの行へ戻る
    private func dragGesture(targets: [CGFloat]) -> some Gesture {
        let range = (targets.first ?? 0)...max(targets.first ?? 0, targets.last ?? 0)
        return DragGesture(minimumDistance: 8)
            .onChanged { value in
                if dragStart == nil {
                    resumeTask?.cancel()
                    let current = browsePosition ?? follow(for: anchorIndex ?? 0, targets: targets)
                    dragStart = current
                    resume = nil
                    browsePosition = current
                    if !userScrolling { withAnimation(.easeOut(duration: 0.25)) { userScrolling = true } }
                }
                guard let start = dragStart else { return }
                // 端より先は、引っぱるほど重くなる
                let raw = start - value.translation.height
                let clamped = min(max(raw, range.lowerBound), range.upperBound)
                browsePosition = clamped + (raw - clamped) / 3
            }
            .onEnded { value in
                guard let start = dragStart else { return }
                dragStart = nil
                let target = min(max(start - value.predictedEndTranslation.height, range.lowerBound), range.upperBound)
                withAnimation(.smooth(duration: 0.6)) { browsePosition = target }
                scheduleResume()
            }
    }

    private func scheduleResume() {
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            resumeDue = true
        }
    }

    /// 指で動かしていた位置から、いまの行へ戻る
    private func resumeToActiveLine() {
        guard let browsing = browsePosition, dragStart == nil else { return }
        withAnimation(.easeOut(duration: 0.3)) { userScrolling = false }
        let live = follow(for: anchorIndex ?? 0, targets: scrollTargets(tops: tops()))
        if playing {
            // 再生中は、行の動きと同じく再生位置から計算して戻す（途中で次の行へ移っても途切れない）
            resume = (at: time, from: browsing - live)
            browsePosition = nil
        } else {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.9)) {
                browsePosition = live
            } completion: {
                if dragStart == nil { browsePosition = nil }
            }
        }
    }
}

/// 歌詞の 1 行。`Equatable` にして `.equatable()` で置くと、受け取る値が前のコマと同じ行（歌っていない、動いていない行）は
/// 作り直さない（毎コマ全部の行で、単語ごとの文字をつなぎ直さない）。見た目は受け取る値だけで決まる
struct LyricLineView: View, Equatable {
    let line: LyricLine
    let isActive: Bool
    let distance: Int
    let unblurred: Bool
    /// カラオケの時計（単語の光り方に使う）。歌っている行と、バックコーラスが残っている行だけに渡す
    var clock: KaraokeRenderer.LineClock?
    /// バックコーラスを光らせるか。行が送られた後も、歌い終わるまでは光らせておく
    var isBackingActive = false
    /// 歌い終わった行。単語単位の行は、カラオケの描き方で浮き上がったままの高さで普通の文字に戻す（戻すときに沈まないように）
    var sung = false
    /// 間奏の行の「•••」の見え具合（0 → 1）。行の位置（高さ）もこれに合わせて変わる
    var interludeVisibility: CGFloat = 0
    /// 文字の大きさと行間（同じ値なら描き直さないよう、環境からではなく外から渡す）
    var sizes = LayoutSizes.compact
    private var tint: Color { Theme.lyricAccent }

    private var alignment: HorizontalAlignment { line.side == .trailing ? .trailing : .leading }
    private var frameAlignment: Alignment { line.side == .trailing ? .trailing : .leading }
    private var textAlignment: TextAlignment { line.side == .trailing ? .trailing : .leading }
    private var anchor: UnitPoint { line.side == .trailing ? .trailing : .leading }
    /// 歌っていない行のぼかし。バックコーラスだけが残っている行では、本編だけをぼかす
    private var blurRadius: CGFloat {
        isActive || unblurred ? 0 : min(CGFloat(distance) * sizes.lyricBlurStep, sizes.lyricBlurLimit)
    }
    private var dimmed: Double { unblurred ? 0.55 : 0.4 }

    var body: some View {
        Group {
            if line.isInterlude {
                if interludeVisibility > 0.01 {
                    InterludeDots(sizes: sizes)
                        .scaleEffect(min(interludeVisibility, 1.1), anchor: .leading)
                        .opacity(min(interludeVisibility, 1))
                        .blur(radius: blurRadius)
                } else {
                    Color.clear.frame(height: sizes.interludeHeight)
                }
            } else {
                VStack(alignment: alignment, spacing: 6) {
                    if !line.text.isEmpty {
                        lyricView(words: line.words, plain: line.text, isActive: isActive, clock: clock?.main,
                                  size: 32 * sizes.lyricScale, weight: .bold)
                            .blur(radius: blurRadius)
                    }
                    // バックコーラスは塗り方は本編と同じで、文字を小さく、色の濃さを本編の 60% にする
                    if !line.backgroundText.isEmpty {
                        lyricView(words: line.background, plain: line.backgroundText, isActive: isBackingActive,
                                  clock: clock?.background, size: 21 * sizes.lyricScale, weight: .semibold)
                            .opacity(0.6)
                            .blur(radius: isBackingActive ? 0 : blurRadius)
                    }
                    // Apple Music と同じく、翻訳は原文の下に小さく、少し控えめな色で出す（単語ごとには光らせない）
                    if let translation = line.translation, !translation.isEmpty {
                        Text(translation)
                            .font(.system(size: 19 * sizes.lyricScale, weight: .semibold))
                            .foregroundStyle(tint.opacity(isActive ? 0.7 : dimmed * 0.8))
                            .padding(.top, 2)
                            .blur(radius: blurRadius)
                    }
                }
                .lineSpacing(sizes.lyricLineSpacing)
                .multilineTextAlignment(textAlignment)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .scaleEffect(isActive ? 1 : sizes.lyricInactiveScale, anchor: anchor)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .padding(line.side == .trailing ? .leading : .trailing, sizes.lyricTrailing)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: isActive)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: isBackingActive)
        .animation(.easeOut(duration: 0.25), value: unblurred)
    }

    /// 歌っている行の単語単位の歌詞は、Apple Music のカラオケのように、色が文字の上を途切れなく流れていく
    /// （KaraokeRenderer で描く）。それ以外の行は普通の文字で出す
    @ViewBuilder
    private func lyricView(words: [LyricWord], plain: String, isActive: Bool, clock: KaraokeRenderer.Clock?,
                           size: CGFloat, weight: Font.Weight) -> some View {
        let font = Font.system(size: size, weight: weight)
        if words.isEmpty {
            // 単語の時刻が無い行。歌っている間だけ明るくする（同じ文字のまま、明るさをなめらかに変える）
            Text(plain).font(font).foregroundStyle(tint.opacity(isActive ? 1 : dimmed))
        } else {
            // カラオケの文字と普通の文字を、いつも重ねて置き、見え具合だけを入れ替える。
            // 文字の部品ごと入れ替えると、クロスフェードにすれば行が大きくなる途中で小さい文字と大きい文字が
            // 重なって残像に見え、その場で入れ替えれば歌い終えた行が一瞬で暗くなってカクッと見える
            let karaoke = isActive && clock != nil
            // 歌っていない行のカラオケの文字（見えていない）は、歌い終えた行なら塗りきり、まだなら塗る前の姿にしておく。
            // こうしておくと、歌い終えて暗くなるときも、歌い始めて明るくなるときも、見た目がつながる
            let idle = KaraokeRenderer.Clock(time: sung ? 1e6 : -1e6,
                                             liftDeadline: nil)
            let shown = clock ?? idle
            let text = karaokeText(words)
            ZStack(alignment: line.side == .trailing ? .topTrailing : .topLeading) {
                // 歌っていない行も、歌っている行と同じラベンダーで薄く出す。カラオケの文字と同じ描き方
                // （同じ時計・同じ浮き上がり）で 1 色に描き、2 枚がずれて重なって見えないようにする
                text
                    .foregroundStyle(tint.opacity(dimmed))
                    .textRenderer(KaraokeRenderer(time: shown.time, liftDeadline: shown.liftDeadline,
                                                  fontSize: size, uniform: true))
                    .opacity(karaoke ? 0 : 1)
                text
                    .foregroundStyle(tint)
                    .textRenderer(KaraokeRenderer(time: shown.time, liftDeadline: shown.liftDeadline, fontSize: size))
                    .opacity(karaoke ? 1 : 0)
            }
            .font(font)
        }
    }
}

/// 1 行の単語を、単語ごとに歌う時間（KaraokeWord）を付けた 1 つの Text にする。
/// Text の + は iOS 26 で非推奨になったので、埋め込みでつなぐ（埋め込みでも単語ごとの属性は残る。KaraokeTextTests で確かめている）
func karaokeText(_ words: [LyricWord]) -> Text {
    guard let first = words.first else { return Text(verbatim: "") }
    return words.indices.dropFirst().reduce(karaokeSegment(first, index: 0)) {
        Text("\($0)\(karaokeSegment(words[$1], index: $1))")
    }
}

private func karaokeSegment(_ word: LyricWord, index: Int) -> Text {
    Text(verbatim: word.text).customAttribute(KaraokeWord(index: index, start: word.start, end: word.end))
}

/// 単語の歌う時間（KaraokeRenderer が塗る位置を決めるのに使う）
struct KaraokeWord: TextAttribute {
    /// 行の中で何番目の単語か（同じ時刻の単語どうしを区別して、1 つの単語の断片をまとめるため）
    var index: Int
    var start: Double
    var end: Double

    func progress(at time: Double) -> Double {
        guard end > start else { return time >= start ? 1 : 0 }
        return min(1, max(0, (time - start) / (end - start)))
    }
}

/// Apple Music のカラオケ風の描き方。
/// まだ歌っていない部分を薄く描き、その上に明るい色を「左から右へ進む、端のぼやけたマスク」越しに重ねる。
/// 歌い始めた単語は少し浮き上がる。
///
/// 見た目は Apple Music の画面録画（2026-12-05 23:44、単語ごとの時刻が分かっている曲）をコマごとに測った結果に合わせてある。
/// - 塗りは単語の時間の中で一定の速さで進む。ぼかしの幅は文字の大きさの約 1.2 倍で、明るさは直線的に変わる
/// - マスクは表示の 1 行（折り返した行ごと）に 1 つで、単語の変わり目でも途切れずに進む
/// - 歌う前の文字は、歌った文字の半分ほどの明るさ（色は `Theme.lyricAccent` で、基本色より少し濃くして差をはっきりさせている。読みやすさは背景を暗くして保つ〈`ArtworkPalette.lyricsDimming`〉）
///
/// ただし塗りの位置は Apple Music と違い、**どの文字も、その文字を歌い始める瞬間にちょうど半分の明るさになる**ように置く（`lead(forGlyphWidth:)`）。
/// Apple Music はぼかしの真ん中を歌っている位置に置くので、文字が半分の明るさになるのは、その文字の時間の真ん中
/// （塗りが文字の真ん中に届くとき）になる。1 文字が長い日本語では、音より 0.1〜0.25 秒遅れて光った。
/// 2026-12-10 に実際の歌詞（お勉強しといてよ・As It Was・Blinding Lights）で文字ごとに計算すると、
/// Apple Music と同じ置き方では日本語の 52%・英語の 14〜16% の文字が、人が遅れに気づく 0.045 秒より遅れて光った。
/// 文字の幅の半分だけ塗りを先に置くと、遅れて光る文字は 0〜1.3% になる
/// （シミュレータの画面の録画〈2026-12-10〉では、文字が半分の明るさになるのは歌詞の時刻の約 0.05 秒前。
/// 再生位置も音より約 0.05 秒早い〈2026-12-05 に録音で測定〉ので、目に見えるのは音の約 0.1 秒前。
/// 映像が音より少し先に来るのは気づかれにくい範囲。2026-12-10〜12-12 は塗りを 0.04 秒遅らせていた）。
/// 表示の行の最初の単語では、歌い始めまでの短い間にぼかしが文字の外から入ってくる
/// （Apple Music のように歌い始めてから入れると、行の頭の文字がほぼすべて 0.08〜0.15 秒遅れて光った）。
/// 行の最後の単語は、歌い終わった瞬間に塗り終わる
///
/// 文字は 2pt ほど浮き上がり（以前に iPhone の Apple Music の画面録画で測ったもの）、塗り（ぼかしの真ん中）が文字の真ん中に届くときにちょうど半分の高さになる。
/// 浮き上がりは、塗りといっしょに進むなだらかな坂（幅 `liftWaveWidth`）で、隣の文字どうしの高さの差が小さく、
/// 文字をまたいで 1 本の波としてつながって見える（`waveLift`。以前は文字ごとに時間で浮かせていて、
/// ゆっくりの歌では隣の文字と高さが大きく違い、文字がばらばらに跳ねて見えた）
struct KaraokeRenderer: TextRenderer {
    var time: Double
    /// この時刻（`time` と同じ時計）までに、すべての単語の浮き上がりを終わらせる（`clock`）
    var liftDeadline: Double?
    /// 文字の大きさ（pt）。ぼかしの幅は、これに比例させる
    var fontSize: CGFloat
    /// まだ歌っていない部分の明るさ（歌った文字に対する割合）
    var unsungOpacity: Double = 0.5
    /// 塗り分けずに、全部の文字を同じ色で描く（浮き上がりだけは同じにする）。
    /// 歌っていない行の文字を、カラオケの文字とぴったり同じ位置に描くのに使う
    var uniform = false

    /// 塗りの端のぼかしの幅（文字の大きさに対する割合）
    static let featherRatio: CGFloat = 1.2
    /// 歌っている位置を、ぼかしの後ろの端（明るくなりきったところ）からどれだけ先に置くか（pt）。
    /// 文字が半分の明るさになるのは、ぼかしの真ん中がその文字の真ん中に届くとき。それが文字の歌い始め
    /// （歌っている位置が文字の左端に来るとき）と重なるよう、ぼかしの真ん中を歌っている位置より文字の幅の半分だけ先に置く。
    /// 文字の幅は表示の行の平均（日本語は文字の大きさとほぼ同じ、英字はその 6 割ほど）。
    /// （Apple Music はぼかしの真ん中を歌っている位置に置く。`feather / 2` にあたる）
    static func lead(feather: CGFloat, glyphWidth: CGFloat) -> CGFloat {
        min(feather / 2, max(0, feather / 2 - glyphWidth / 2))
    }
    /// 浮き上がる高さ（pt）と、浮き上がるのにかける時間（秒）。
    /// Apple Music の画面録画をコマ送りで測ると、単語は歌われる少し前から浮き始め、約 1 秒かけて 2pt ほど上がる
    static let liftHeight: CGFloat = 2
    static let liftDuration: Double = 1.0
    /// 次の行へ移る前に浮かせきるとき（`liftDeadline`）、塗りが文字の真ん中に届く何秒前から時間で押し上げ始めるか
    static let liftLead: Double = liftDuration / 2

    /// 行のカラオケを描くときの時計
    struct Clock: Equatable {
        /// 塗りと浮き上がりに使う時刻。行の終わりのほうでは、本当の時刻より先に進む
        var time: Double
        /// この時刻（`time` と同じ時計）までに、すべての単語の浮き上がりを終わらせる
        var liftDeadline: Double?
    }

    /// 行の本編の歌詞とバックコーラスの時計。動かさないものは nil
    struct LineClock: Equatable {
        var main: Clock?
        var background: Clock?
    }

    /// 次の行へ移る時刻（`switchAt`）までに、行の塗りと浮き上がりがすべて終わるようにした時計。
    ///
    /// テンポの速い曲では、行を歌い終わる前に次の行へ移る（次の行の歌い始めの `transitionDuration` 秒前。`switchTime`）。
    /// そのままだと塗りの途中で行が切り替わるので、塗り終わり（最後の単語の歌い終わり）が
    /// 移る時刻より遅い行は、行の終わりのほうだけ時計を速めて（ふつうは 1.5 倍。行が短ければそれより速く）、移る時刻ちょうどに塗り終える。
    /// 歌より少し先に塗ることになるが、行の途中で切り替わるより自然に見える。
    /// 浮き上がりは `liftDeadline`（移る時刻）までに終わるよう、`KaraokeRenderer` で速める
    static func clock(for words: [LyricWord], lineStart: Double, switchingAt deadline: Double?,
                      at time: Double) -> Clock {
        // 毎コマ呼ばれるので、配列を作らずに最小・最大を探す
        guard let deadline, let first = words.lazy.map(\.start).min(), let last = words.lazy.map(\.end).max() else {
            return Clock(time: time, liftDeadline: nil)
        }
        let finish = last
        guard finish > deadline else { return Clock(time: time, liftDeadline: deadline) }
        // 速め始める時刻。遅れ（finish - deadline）の 2 倍だけ前から速めると、時計は 1.5 倍で進む。
        // 行が短くてそこまでさかのぼれなければ、行の最初から速める
        let from = max(first, lineStart, deadline - 2 * (finish - deadline))
        let warped: Double
        if time <= from {
            warped = time
        } else if time >= deadline || deadline - from < 0.05 {
            warped = time >= deadline ? finish + (time - deadline) : time
        } else {
            warped = from + (time - from) * (finish - from) / (deadline - from)
        }
        return Clock(time: warped, liftDeadline: finish)
    }

    /// バックコーラスの時計。行が送られた後も塗り続けるので、移る時刻に合わせて速めず、歌のとおりに進める。
    /// 送られた行は、塗り終えて浮き上がりも落ち着いたら nil（描き直しをやめる）
    static func backingClock(for line: LyricLine, isActive: Bool, at time: Double) -> Clock? {
        guard let end = line.backingEnd, isActive || time < end + liftTailDuration else { return nil }
        return Clock(time: time, liftDeadline: nil)
    }

    /// 浮き上がりの坂の幅（文字の大きさに対する割合）。広いほど隣の文字どうしの高さの差が小さく、なめらかにつながる
    static let liftWaveWidthRatio: CGFloat = 5
    /// 行を歌い終えたあと、坂の残り（まだ浮ききっていない最後の文字）を浮かせきるのにかける時間（秒）
    static let liftTailDuration: Double = 0.6

    /// 浮き上がりの坂の上での高さ。`middle` は塗り（ぼかしの真ん中）の位置、`x` は文字の真ん中。
    /// 塗りが文字の真ん中に届くときに半分の高さで、そこから坂の幅の半分だけ前から浮き始め、半分だけ後で浮ききる。
    /// `forced`（0〜1）があれば、少なくともそこまでは浮かせる（次の行へ移る前に浮かせきるため）
    static func waveLift(middle: CGFloat, x: CGFloat, width: CGFloat, forced: Double? = nil) -> CGFloat {
        var t = min(1, max(0, Double((middle - x) / width) + 0.5))
        if let forced { t = max(t, min(1, max(0, forced))) }
        let eased = t * t * t * (t * (t * 6 - 15) + 10)
        return liftHeight * CGFloat(eased)
    }

    /// 表示の 1 行の中の、単語の断片の位置と受け持つ時間
    struct Piece {
        var start: Double
        var end: Double
        var minX: CGFloat
        var maxX: CGFloat
    }

    /// 表示の 1 行の、歌っている位置の x（ぼかしの後ろの端から `lead` だけ先）。
    /// 断片の中では時間に比例して左端から右端へ進み、断片の間（歌っていない間）は止まる。
    /// 歌い始める前は、ぼかし（幅 `feather`）が文字にかからない位置で待ち、行の最初の断片と同じ速さで入ってくる
    /// （入ってくるのにかける時間は長くても 0.3 秒）。行の最後の断片は、歌い終わりにぼかしの後ろの端が文字の右端に来るまで進む
    /// （時刻と x の折れ線の頂点を返す。時刻も x も減らない。ある時刻の位置は `position(on:at:)`）
    static func knots(_ pieces: [Piece], feather: CGFloat, lead: CGFloat) -> [(time: Double, x: CGFloat)] {
        guard let first = pieces.first, let last = pieces.last else { return [] }
        let speed = first.end > first.start ? (first.maxX - first.minX) / CGFloat(first.end - first.start) : 0
        let entry = speed > 0 ? min(0.3, Double((feather - lead) / speed)) : 0
        var knots: [(time: Double, x: CGFloat)] = [(first.start - entry, first.minX - (feather - lead))]
        for (index, piece) in pieces.enumerated() {
            knots.append((piece.start, piece.minX))
            knots.append((piece.end, index == pieces.count - 1 ? last.maxX + lead : piece.maxX))
        }
        // 時刻が前後している単語（重なった歌い方）でも、塗りは戻らないようにする
        for index in knots.indices.dropFirst() where knots[index].time < knots[index - 1].time {
            knots[index].time = knots[index - 1].time
        }
        return knots
    }

    static func position(on knots: [(time: Double, x: CGFloat)], at time: Double) -> CGFloat {
        guard let lastKnot = knots.last else { return 0 }
        guard let next = knots.firstIndex(where: { $0.time > time }) else { return lastKnot.x }
        guard next > 0 else { return knots[0].x }
        let a = knots[next - 1], b = knots[next]
        return a.x + (b.x - a.x) * CGFloat((time - a.time) / (b.time - a.time))
    }

    /// 歌っている位置が `x` に届く時刻（`position(on:at:)` の逆）
    static func time(on knots: [(time: Double, x: CGFloat)], reaching x: CGFloat) -> Double? {
        guard let first = knots.first else { return nil }
        if x <= first.x { return first.time }
        for index in knots.indices.dropFirst() where knots[index].x >= x {
            let a = knots[index - 1], b = knots[index]
            guard b.x > a.x else { return b.time }
            return a.time + (b.time - a.time) * Double((x - a.x) / (b.x - a.x))
        }
        return knots.last?.time
    }

    /// 1 つの単語が複数の断片（run）に分かれて描かれるとき、それぞれの断片が受け持つ時間。
    ///
    /// 単語は、折り返しで複数の行にまたがったり、同じ行の中でも日本語と英字でフォントが変わって
    /// 別の断片になったりする。断片ごとに単語全体の時間で塗ると、すべての断片が同時に塗られてしまう
    /// （1 行まるごと 1 単語の歌詞では、折り返した 2 行目が 1 行目と並んで塗られる）。
    /// 単語の時間を、表示順に断片の幅に比例して分け、前の断片を塗り終えてから次の断片を塗る
    static func segments(of layout: Text.Layout) -> [(start: Double, end: Double)] {
        var pieces: [(word: KaraokeWord, width: CGFloat)] = []
        for line in layout {
            for run in line {
                guard let word = run[KaraokeWord.self] else { continue }
                pieces.append((word, run.typographicBounds.rect.width))
            }
        }
        var result: [(start: Double, end: Double)] = []
        result.reserveCapacity(pieces.count)
        var first = 0
        while first < pieces.count {
            let word = pieces[first].word
            var last = first
            while last + 1 < pieces.count, pieces[last + 1].word == word { last += 1 }
            let total = pieces[first...last].reduce(0) { $0 + $1.width }
            let duration = word.end - word.start
            var covered: CGFloat = 0
            for index in first...last {
                let from = total > 0 ? covered / total : CGFloat(index - first) / CGFloat(last - first + 1)
                covered += pieces[index].width
                let to = total > 0 ? covered / total : CGFloat(index - first + 1) / CGFloat(last - first + 1)
                result.append((word.start + duration * Double(from), word.start + duration * Double(to)))
            }
            first = last + 1
        }
        return result
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let segments = Self.segments(of: layout)
        let feather = fontSize * Self.featherRatio
        var piece = 0
        for line in layout {
            // 表示の行ごとの塗りの進み方（行の中の単語すべてで 1 つのマスクを使う）
            var pieces: [Piece] = []
            // 文字の平均の幅（空白は除く）
            var glyphWidths: CGFloat = 0
            var glyphCount = 0
            for run in line where run[KaraokeWord.self] != nil {
                let bounds = run.typographicBounds.rect
                let segment = segments[piece + pieces.count]
                pieces.append(Piece(start: segment.start, end: segment.end, minX: bounds.minX, maxX: bounds.maxX))
                for glyph in run {
                    let width = glyph.typographicBounds.rect.width
                    guard width > fontSize * 0.35 else { continue }
                    glyphWidths += width
                    glyphCount += 1
                }
            }
            piece += pieces.count
            let lead = Self.lead(feather: feather,
                                 glyphWidth: glyphCount > 0 ? glyphWidths / CGFloat(glyphCount) : fontSize)
            let knots = Self.knots(pieces, feather: feather, lead: lead)
            let edge = Self.position(on: knots, at: time) - lead
            // 浮き上がりの坂の位置（塗りの真ん中）。行を歌い終えたあとは、残りを `liftTailDuration` で浮かせきるよう進め続ける
            let waveWidth = fontSize * Self.liftWaveWidthRatio
            let rowEnd = knots.last?.time ?? time
            let waveMiddle = edge + feather / 2
                + CGFloat(max(0, time - rowEnd) / Self.liftTailDuration) * waveWidth

            for run in line {
                guard run[KaraokeWord.self] != nil else {
                    context.draw(run)
                    continue
                }
                // 文字ごとに、塗り（ぼかしの真ん中）がその文字の真ん中に届く時刻を中心に浮き上がらせる。
                // 塗りが文字を順に通り過ぎるのに合わせて、浮き上がりが左から右へ波のように伝わる
                // （Mac の Apple Music の画面録画〈2026-12-05 23:44〉でも、文字は塗られた順に少しずつ遅れて浮き上がる）。
                // 単語の歌い始めの時刻で浮かせると、塗りの位置を歌より少し早めた分（`lead`）と、行の最初の単語で
                // ぼかしが外から入ってくる分だけ、浮き上がりが塗りより遅れるので、塗りが届く時刻に合わせる。
                // ぼかしの真ん中は歌っている位置より (feather / 2 - lead) 先にある
                for index in run.indices {
                    let glyph = run[index]
                    let bounds = glyph.typographicBounds.rect
                    var glyphContext = context
                    // 塗りといっしょに進む坂の上の高さで浮かせる。浮いたまま戻さない
                    // 次の行へ移る時刻（`liftDeadline`）があれば、それまでに浮ききるよう、塗りが届く少し前から時間でも押し上げる
                    var forced: Double?
                    if let liftDeadline,
                       let arrival = Self.time(on: knots, reaching: bounds.midX - (feather / 2 - lead)) {
                        let begin = arrival - Self.liftLead
                        forced = liftDeadline - begin > 0.05 ? (time - begin) / (liftDeadline - begin) : 1
                    }
                    glyphContext.translateBy(x: 0, y: -Self.waveLift(middle: waveMiddle, x: bounds.midX,
                                                                      width: waveWidth, forced: forced))

                    // 浮き上がりは 1 秒かけて 2pt しか動かないので、文字の位置をピクセルに揃えて描くと
                    // 1 ピクセルずつ段々に動いてカクついて見える。揃えずに描いて、なめらかに動かす
                    if uniform || edge >= bounds.maxX + 2 {
                        // 塗り終わった文字はマスクなしで明るく描く
                        glyphContext.draw(glyph, options: .disablesSubpixelQuantization)
                        continue
                    }
                    var unsung = glyphContext
                    unsung.opacity = unsungOpacity
                    unsung.draw(glyph, options: .disablesSubpixelQuantization)

                    guard edge + feather > bounds.minX else { continue }
                    var sung = glyphContext
                    let maskRect = bounds.insetBy(dx: -2, dy: -bounds.height * 0.4)
                    sung.clipToLayer { mask in
                        mask.fill(Path(maskRect), with: .linearGradient(
                            Gradient(stops: [.init(color: .white, location: 0), .init(color: .clear, location: 1)]),
                            startPoint: CGPoint(x: edge, y: 0),
                            endPoint: CGPoint(x: edge + feather, y: 0)))
                    }
                    sung.draw(glyph, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}

/// 間奏中の「• • •」
struct InterludeDots: View {
    var sizes = LayoutSizes.compact

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: sizes.interludeGap) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = sin(t * 2.4 - Double(index) * 0.7)
                    Circle()
                        .frame(width: sizes.interludeDot, height: sizes.interludeDot)
                        .opacity(0.45 + 0.55 * (phase + 1) / 2)
                        .scaleEffect(0.8 + 0.25 * (phase + 1) / 2)
                }
            }
            .foregroundStyle(Theme.lyricAccent)
            .frame(height: sizes.interludeHeight)
        }
    }
}

struct PlainLyricsView: View {
    @Environment(\.layoutSizes) private var sizes
    let lines: [String]
    var source: LyricsSource?

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("この曲は時間同期されていない歌詞です")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 16)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 24 * sizes.lyricScale, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 時間同期の歌詞と同じく、最後に取得元を出す
                if let source {
                    LyricsCredit(source: source)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.top, 12)
                }
                Color.clear.frame(height: 120)
            }
        }
    }
}

/// 歌詞の取得元の表示。リンクがある取得元（lrc.red）はタップで開けるようにする
struct LyricsCredit: View {
    let source: LyricsSource

    var body: some View {
        if let link = source.link {
            Link(destination: link) {
                Text("歌詞提供: \(source.displayName)").underline()
            }
            .tint(.white.opacity(0.6))
        } else {
            Text("歌詞提供: \(source.displayName)")
        }
    }
}
