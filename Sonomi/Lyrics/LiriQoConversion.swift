import Foundation

/// LiriQo の候補を、表示する歌詞（`LyricLine`）に変える
extension LiriQoClient {
    static func state(from track: Track) -> LyricsStore.State {
        let timed = track.timed ?? []
        if track.syncLevel != "plain", !timed.isEmpty {
            let wordSynced = timed.contains { $0.words?.isEmpty == false }
            var agents: [String] = []
            for line in timed { if let agent = line.agent, !agents.contains(agent) { agents.append(agent) } }
            var lines: [LyricLine] = []
            /// 本編の行の、`lines` での位置とキー（バックコーラスを結び付ける先を探すため）
            var mains: [(index: Int, key: String?)] = []
            for line in timed {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, line.isInstrumental != true else { continue }
                let words = wordSynced ? karaokeWords(spaced(line.words ?? [], in: text)) : []
                // 行単位の歌詞の終わりは推定値（開始 + 5秒）なので使わない
                let end = wordSynced ? line.end.map { $0 / 1000 } : nil
                let start = line.start / 1000

                // Apple Music のバックコーラスは別の行で返ってくるので、本編の行の小さい文字として付ける
                // （TTML の x-bg と同じ形）。同じキーの本編の行、なければ歌っている間に始まる直前の本編の行に付ける
                if line.isBackground == true {
                    let target = mains.last(where: { line.key != nil && $0.key == line.key })?.index
                        ?? mains.last.map(\.index).flatMap { index in
                            let main = lines[index]
                            return main.time <= start && start <= (main.endTime ?? .infinity) ? index : nil
                        }
                    if let target {
                        var main = lines[target]
                        main.background += words
                        main.backgroundText = [main.backgroundText, text].filter { !$0.isEmpty }.joined(separator: " ")
                        if let end, let mainEnd = main.endTime { main.endTime = max(mainEnd, end) }
                        lines[target] = main
                        continue
                    }
                    // 結び付ける本編の行が無ければ、バックコーラスだけの行にする
                    lines.append(LyricLine(id: 0, time: start, text: "", endTime: end,
                                           background: words, backgroundText: text, side: side(of: line, agents)))
                    continue
                }
                mains.append((lines.count, line.key))
                lines.append(LyricLine(id: 0, time: start, text: text, endTime: end, words: words,
                                       side: side(of: line, agents)))
            }
            if lines.contains(where: { !$0.isInterlude }) { return .synced(LyricLine.finalize(lines)) }
        }
        if let plain = track.plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plain(plain.components(separatedBy: .newlines))
        }
        return .notFound
    }

    /// 2人以上の歌い手がいるときは、2人目以降を交互に右寄せ（Apple Musicのデュエット表示）
    private static func side(of line: TimedLine, _ agents: [String]) -> LyricLine.Side {
        guard agents.count >= 2, let agent = line.agent, let index = agents.firstIndex(of: agent) else { return .leading }
        return index % 2 == 1 ? .trailing : .leading
    }

    /// LiriQo の単語単位の歌詞を、カラオケ風の表示（`KaraokeRenderer`）が前提にしている
    /// Apple Music・lrc.red と同じ粒度にそろえる。
    ///
    /// - PetitLyrics などは英語も 1 文字ずつ時刻が付いている（1 文字 0.05 秒ほど）。そのままだと文字ごとに
    ///   浮き上がって跳ねて見えるので、続いている英数字の 1 文字ずつの単位を 1 単語にまとめる
    /// - 日本語は 1 文字ずつのままにするが、小さいかな・長音符・句読点は前の文字にまとめる
    /// - 空白だけの単位は、前の単語の後ろの空白にする
    /// - 長さがほとんど無い単位（Kuwo・PetitLyrics に多い）は塗りが一瞬で切り替わるので、次の単語とまとめる
    static func karaokeWords(_ input: [LyricWord]) -> [LyricWord] {
        func merged(_ a: LyricWord, _ b: LyricWord) -> LyricWord {
            LyricWord(start: min(a.start, b.start), end: max(a.end, b.end), text: a.text + b.text)
        }
        func isLatin(_ character: Character?) -> Bool {
            guard let character else { return false }
            return character.isASCII && (character.isLetter || character.isNumber || character == "'")
                || "’-".contains(character)
        }
        /// 小さいかな・長音符・句読点は、前の文字と一緒に光らせる（Apple Music の「メディ·ア」のように）
        func attachesToPrevious(_ text: String) -> Bool {
            "ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶーゕゖ、。，．！？!?,.…・」』）)".contains(text)
        }
        var words: [LyricWord] = []
        for word in input {
            let body = word.text.trimmingCharacters(in: .whitespaces)
            if body.isEmpty {
                if let last = words.indices.last, !words[last].text.hasSuffix(" ") { words[last].text += " " }
                continue
            }
            if let last = words.last, !last.text.hasSuffix(" "), body.count == 1,
               (isLatin(last.text.last) && isLatin(body.first)) || attachesToPrevious(body) {
                words[words.count - 1] = merged(last, word)
            } else {
                words.append(word)
            }
        }
        var result: [LyricWord] = []
        var pending: LyricWord?
        for word in words {
            let word = pending.map { merged($0, word) } ?? word
            pending = nil
            if word.end - word.start < 0.03 {
                pending = word
            } else {
                result.append(word)
            }
        }
        if let pending {
            if let last = result.indices.last { result[last] = merged(result[last], pending) } else { result.append(pending) }
        }
        return result
    }

    /// LiriQo の単語には間の空白が入っていないので、行の文字列と突き合わせて
    /// 各単語の後ろの空白を補う（TTML から読んだ単語と同じ形にする）
    static func spaced(_ words: [Word], in text: String) -> [LyricWord] {
        var cursor = text.startIndex
        return words.map { word in
            var piece = word.text
            if let range = text.range(of: word.text, range: cursor..<text.endIndex) {
                cursor = range.upperBound
                let gap = text[cursor...].prefix { $0.isWhitespace }
                if !gap.isEmpty, !piece.hasSuffix(" ") { piece += " " }
                cursor = text.index(cursor, offsetBy: gap.count)
            }
            return LyricWord(start: word.start / 1000, end: word.end / 1000, text: piece)
        }
    }
}
