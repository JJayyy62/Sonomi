import Foundation

/// 「Oh」「woo」「yeah」のような感嘆詞・掛け声の見分け。
///
/// 行の中の感嘆詞を訳さずに残すのは、プロンプトでモデルに頼む（`TranslationPrompt`）。ここで見分けるのは、
/// - 感嘆詞だけの行：モデルに渡さず、訳も付けない
/// - 訳に原文のまま残った言葉のうち、感嘆詞：訳し残しとみなさない（`TranslationReview`）
enum Interjections {
    /// 1 回だけでも感嘆詞・掛け声とみなすつづり。伸ばした書き方（ohhh, yeahhh, woooo など）も含める。
    /// ほかの言語でふつうの言葉になるもの（ha, ho, he, la, no など）は入れない
    private static let sound: Regex<Substring> = {
        let spellings = [
            "o+h+", "o{2,}h*", "o+w+", "o+u+c+h+", "a+h+", "a{2,}", "a+w{2,}", "a+o+w+", "a+y+e*", "a+r+g+h+", "e+y+", "e+h+",
            "e{3,}", "u+h+", "u+g+h+", "h+u+h+", "h+a+h+", "(?:ha){2,}h*", "(?:he){2,}h*", "h+e{2,}", "h+o{2,}",
            "h+e+y+", "h*m{2,}", "h+m+", "w+h*o{2,}h*", "w+h*o+a+h*", "w+o+h+", "w+o+w+", "w+a+h+", "w+h*e{3,}", "y+e+a+h+",
            "y+a+h+", "y+a+y+", "y+o+w+", "y+e{2,}", "s+h{2,}", "p+s+t+", "b+r{2,}", "g+r{2,}",
            "s+k+r+t+", "s+k+r{2,}t*", "woop", "whoop", "shamone?", "cha'?mone?",
        ]
        return try! Regex("(?:" + spellings.joined(separator: "|") + ")", as: Substring.self)
    }()

    /// 繰り返して歌うときだけ掛け声とみなす音（「la la la」「da-na-na」「doo doo」）。
    /// 1 つだけなら「La noche」のような冠詞などかもしれない
    private static let syllable = /[bdhlnrty]a+h*|[dlr]u+h*|[bd]o{2,}|sha+|[dt]um|dom|ti|ri|di|li|oh?/

    /// 離して繰り返すと、ほかの言語のふつうの言葉と区別できない音（ドイツ語の「Du, du hast」、スペイン語の「Ya, ya me」など）
    private static let ambiguous: Set<Substring> = ["du", "di", "ti", "ri", "li", "ya"]

    /// 意味のない音を長く並べた詠唱（「Ma ma se, ma ma sa, ma ma coo sa」）に出てくる音。
    /// 短い行ではふつうの言葉なので、行がこれだけで 6 つ以上続くときに限る
    private static let chant = /[ms]a+h*|mama|se|say|coo|makossa/

    private static func isSound(_ word: Substring) -> Bool { word.wholeMatch(of: sound) != nil }
    private static func isSyllable(_ word: Substring) -> Bool { word.wholeMatch(of: syllable) != nil }

    private static func words(_ text: some StringProtocol) -> [Substring] {
        Substring(text.lowercased().replacingOccurrences(of: "’", with: "'")).split { !$0.isLetter && $0 != "'" }
            .map { $0.drop { $0 == "'" } }.filter { !$0.isEmpty }
    }

    /// 1 つの言葉（空白で区切ったもの）だけで掛け声と分かるか。「na-na-na」「oh-no-no」「Dy-na-na-na」なども含める
    private static func isSung(token: some StringProtocol) -> Bool {
        let pieces = words(token)
        guard pieces.count > 1 else { return pieces.first.map(isSound) ?? false }
        if pieces.allSatisfy({ isSound($0) || isSyllable($0) }) { return true }
        // 「no」は、感嘆詞とつながっているときだけ
        if pieces.contains(where: isSound), pieces.allSatisfy({ isSound($0) || isSyllable($0) || $0 == "no" }) { return true }
        // 言葉の一部を伸ばして歌うもの
        return pieces.count >= 3 && pieces.dropFirst().allSatisfy(isSyllable)
    }

    /// 言葉の並びそれぞれが、掛け声か。「la」のような音は、同じ音が続くところだけ
    private static func marks(_ tokens: [Substring]) -> [Bool] {
        let keys = tokens.map { words($0) }
        return tokens.indices.map { index in
            if isSung(token: tokens[index]) { return true }
            guard keys[index].count == 1, isSyllable(keys[index][0]),
                  !ambiguous.contains(keys[index][0]) else { return false }
            return (index > 0 && keys[index - 1] == keys[index])
                || (index + 1 < keys.count && keys[index + 1] == keys[index])
        }
    }

    private static func tokens(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }

    /// 感嘆詞や掛け声だけの行か
    static func isOnly(_ text: String) -> Bool {
        let tokens = tokens(text).filter { !words($0).isEmpty }
        guard !tokens.isEmpty else { return false }
        if marks(tokens).allSatisfy({ $0 }) { return true }
        // 「ba, da」「la, lu」のように違う音が並ぶ行。短い冠詞だけの行と区別するため、感嘆詞か 3 つ以上の音を求める
        let pieces = tokens.flatMap { words($0) }
        if pieces.count >= 6, pieces.allSatisfy({ isSound($0) || isSyllable($0) || $0.wholeMatch(of: chant) != nil }),
           !pieces.allSatisfy(ambiguous.contains) { return true }
        return pieces.allSatisfy { isSound($0) || isSyllable($0) } && !pieces.allSatisfy(ambiguous.contains) && (pieces.contains(where: isSound) || pieces.count >= 3)
    }
}
