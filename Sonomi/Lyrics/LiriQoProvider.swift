import Foundation

/// LiriQo がまとめて探す取得元のうち、このアプリで使うもの。
///
/// 取得元を足す・優先順位を変えるときは、
/// 1. `all` の並びを変える（新しい取得元なら `LyricsSource` にも case を足す）
/// 2. 変えたことで順番が下になった取得元を `LyricsOrderChange.all` に足す（端末に保存した歌詞を探し直すため）
struct LiriQoProvider: Sendable {
    /// LiriQo が返す `provider`
    let id: String
    let source: LyricsSource
    /// 曲の頭に、歌詞ではないクレジット行が付くか（`LiriQoClient.withoutCredits` で取り除く）
    var hasCredits = false
    /// ほかの取得元に歌詞が無くても、同じ曲の歌詞とみなすか。70 曲で、ほかのどの取得元とも違う歌詞（別の曲）を返したのは、
    /// KuGou は 42 曲中 0 曲、YouTube Music は 19 曲中 5 曲、Apple Music は 23 曲中 2 曲、Unison は 5 曲中 1 曲（2026-12-28）
    var isReliableAlone = false

    /// 使う取得元（優先する順）。これ以外（Kuwo・NetEase・QQ Music など）は使わない
    /// （KuGou は中国の配信サービスの中で一番正確だった。
    ///   30 曲で比べて、見つかったのは 25 曲・すべて単語単位・正確さ 0.97、混ざるのはクレジット行くらい）
    /// PetitLyrics は一時、ほかのどこにも歌詞が無いときだけ使っていたが、Unison の次に上げた（2026-12-23）
    static let all = [
        LiriQoProvider(id: LiriQoClient.appleMusic, source: .liriqoAppleMusic),
        LiriQoProvider(id: LiriQoClient.unison, source: .liriqoUnison),
        LiriQoProvider(id: LiriQoClient.petitLyrics, source: .liriqoPetitLyrics),
        LiriQoProvider(id: LiriQoClient.kugou, source: .liriqoKuGou, hasCredits: true, isReliableAlone: true),
        LiriQoProvider(id: LiriQoClient.lrclib, source: .liriqoLRCLIB),
        LiriQoProvider(id: LiriQoClient.youtubeMusic, source: .liriqoYouTubeMusic),
    ]

    static func of(_ track: LiriQoClient.Track) -> LiriQoProvider? { all.first { $0.id == track.provider } }
}

extension LiriQoClient {
    static let appleMusic = "apple_music_liriqo"
    static let unison = "unison_community"
    static let petitLyrics = "petitlyrics"
    static let lrclib = "lrclib"
    static let youtubeMusic = "ytm_line"
    static let kugou = "kugou_legato"
    static let allowedProviders = LiriQoProvider.all.map(\.id)

    /// LyricFind の歌詞か。LiriQo に LyricFind だけの取得元は無く、YouTube Music の歌詞の提供元として返ってくる
    /// （ほかの提供元は Musixmatch など。12 曲のうち YouTube Music の歌詞があった 6 曲で、3 曲が LyricFind。2026-12-23）
    static func isLyricFind(_ track: Track) -> Bool {
        track.provider == youtubeMusic && track.upstreamProvider?.localizedCaseInsensitiveContains("LyricFind") == true
    }

    /// 歌詞の下の「歌詞提供」に出す取得元
    static func source(of track: Track) -> LyricsSource {
        if track.upstreamProvider == directLRCLIB { return .lrclib }
        if isLyricFind(track) { return .liriqoLyricFind }
        return LiriQoProvider.of(track)?.source ?? .liriqo
    }
}

/// 取得元の優先順位を変えた記録。変える前に保存した歌詞のうち、いまなら別の取得元の歌詞になるかもしれないものを探し直す
struct LyricsOrderChange: Sendable {
    /// 変えた日時
    let date: Date
    /// 順番が下になった取得元
    let lowered: Set<LyricsSource>
    /// 時刻なしの歌詞も探し直すか（上げた取得元に、時刻付きの歌詞があるかもしれないとき）
    var includesUntimed = false

    static let all = [
        // lrc.red を Apple Music より優先するようにした（2026-12-12 00:00 JST）
        LyricsOrderChange(date: Date(timeIntervalSince1970: 1_797_001_200), lowered: [.liriqoAppleMusic]),
        // PetitLyrics を KuGou などより優先するようにした（2026-12-23 21:44 JST）
        LyricsOrderChange(date: Date(timeIntervalSince1970: 1_798_029_858),
                          lowered: [.liriqoKuGou, .liriqoLRCLIB, .liriqoYouTubeMusic, .liriqoLyricFind],
                          includesUntimed: true),
        // LyricsDB に時刻付きの歌詞があれば、行単位でも、単語単位のほかの歌詞より優先するようにした（2027-01-01）。
        // 日時は、新しい版を入れるまでに保存した分も探し直すように、翌日の 00:00 JST にしてある
        LyricsOrderChange(date: Date(timeIntervalSince1970: 1_798_815_600), lowered: [.lrcRed, .liriqoAppleMusic]),
    ]

    /// 保存した歌詞を探し直すか
    static func isOutdated(source: LyricsSource?, isUntimed: Bool, savedAt: Date) -> Bool {
        all.contains { change in
            savedAt < change.date
                && ((change.includesUntimed && isUntimed) || source.map(change.lowered.contains) == true)
        }
    }
}
