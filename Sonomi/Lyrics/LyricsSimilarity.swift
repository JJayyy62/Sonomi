import Foundation

/// 歌詞どうしがどれだけ同じかを測る（別の曲に当たっていないかを確かめるため）。
/// 大文字小文字・全角半角・繁体字と簡体字・記号や空白の違いは無視し、行の中の 2 文字ずつの組の
/// 重なり（Dice 係数、同じ組は 1 回と数える）で比べる。行の順番や分け方が違っても、同じ歌詞なら 1 に近くなる
enum LyricsSimilarity {
    struct Profile {
        let pairs: Set<String>

        init(_ lines: [String]) {
            var pairs = Set<String>()
            let separators = CharacterSet(charactersIn: "()（）[]【】「」,，、")
            for line in lines {
                var text = line.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
                text = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
                for part in text.components(separatedBy: separators) {
                    let characters = Array(part.filter { $0.isLetter || $0.isNumber })
                    guard characters.count >= 2 else { continue }
                    for index in 0..<(characters.count - 1) {
                        pairs.insert(String([characters[index], characters[index + 1]]))
                    }
                }
            }
            self.pairs = pairs
        }

        func similarity(to other: Profile) -> Double {
            guard !pairs.isEmpty, !other.pairs.isEmpty else { return 0 }
            return 2 * Double(pairs.intersection(other.pairs).count) / Double(pairs.count + other.pairs.count)
        }
    }
}
