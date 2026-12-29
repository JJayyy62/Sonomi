import Foundation

/// シャッフルの曲順の計算と、Sonos のキューを並べ替える手順（通信はしない。命令は呼び出し側が渡す）。
/// 曲は URI で見分ける。同じ曲が複数あれば、前から順に対応させる
enum QueueShuffle {
    /// 先頭から `keep` 曲はそのままにして、それより後ろをランダムにした順（いまのキューの位置の並び）
    static func shuffled(count: Int, keeping keep: Int) -> [Int] {
        let keep = min(max(keep, 0), count)
        return Array(0..<keep) + Array(keep..<count).shuffled()
    }

    /// シャッフルを解除したときの順。先頭から `keep` 曲（最後がいまの曲）はそのままにして、
    /// 元の順でいまの曲の後に続く曲を先に、いまの曲より前だった曲のうちまだ流れていないものをその後に並べる
    static func unshuffled(_ uris: [String], original: [String], keeping keep: Int) -> [Int] {
        let keep = min(max(keep, 0), uris.count)
        var positions: [String: [Int]] = [:]
        for (index, uri) in original.enumerated().reversed() { positions[uri, default: []].append(index) }
        let rank = uris.map { positions[$0]?.popLast() ?? Int.max }
        let current = keep > 0 && rank[keep - 1] != Int.max ? rank[keep - 1] : -1
        let tail = (keep..<uris.count).sorted {
            (rank[$0] > current ? 0 : 1, rank[$0], $0) < (rank[$1] > current ? 0 : 1, rank[$1], $1)
        }
        return Array(0..<keep) + tail
    }

    /// キューの中身が変わったあとの、シャッフル前の曲順の記録。
    /// 曲が足されただけなら後ろに足し、消されただけなら除く。別のキューに置き換わっていたら nil
    static func reconciled(original: [String], with uris: [String]) -> [String]? {
        guard !uris.isEmpty else { return nil }
        var unmatched: [String: Int] = [:]
        for uri in uris { unmatched[uri, default: 0] += 1 }
        var kept: [String] = []
        for uri in original {
            guard let count = unmatched[uri], count > 0 else { continue }
            unmatched[uri] = count - 1
            kept.append(uri)
        }
        let removed = original.count - kept.count
        let added = uris.count - kept.count
        // 半分より多く消えたときと、消えて足されたときは、別のキューとみなす
        if removed > 0, added > 0 || removed * 2 > original.count { return nil }
        guard added > 0 else { return kept }
        var result = kept
        for uri in uris {
            guard let count = unmatched[uri], count > 0 else { continue }
            unmatched[uri] = count - 1
            result.append(uri)
        }
        return result
    }

    /// 新しいキューを `first` 番目（0 から）の曲から再生し始める。選んだ曲はキューの先頭へ動かす。
    ///
    /// キューにつないだ時点で、Sonos の再生位置は元の 1 曲目にある。別の曲をその前へ動かすと、再生位置は
    /// 元の 1 曲目に付いて 2 番目へずれるため、動かしたあとで必ず先頭を選び直す（選び直さないと、いつも元の 1 曲目が流れる）
    @MainActor
    static func start(first: Int, move: (_ from: Int, _ to: Int) async throws -> Void,
                      seek: (_ index: Int) async throws -> Void, play: () async throws -> Void) async throws {
        if first > 0 { try await move(first, 0) }
        try await seek(0)
        try await play()
    }
}

/// キューの並べ替え 1 回分。Sonos には 1 曲ずつ動かす命令しかないので、前から順に、来るべき曲をその位置へ動かす。
/// 曲が多いと数秒かかるため、途中でやめることと、途中で押された曲へ移ることができる
@MainActor
final class QueueReorder {
    /// 並べ替えた後の順（並べ替える前の位置の並び）
    let order: [Int]
    /// いま Sonos にある順
    private var current: [Int]
    private var requested: Int?
    private var finished = false

    init(order: [Int]) {
        self.order = order
        current = Array(order.indices)
    }

    /// 並べ替えた後の `index` 番目の曲へ移るよう頼む。もう終わっていれば false（呼び出し側がふつうに移る）
    func jump(to index: Int) -> Bool {
        guard !finished, order.indices.contains(index) else { return false }
        requested = index
        return true
    }

    /// 最後まで並べ替えたら true、途中でやめたら false
    func run(isCancelled: () -> Bool, move: (_ from: Int, _ to: Int) async throws -> Void,
             play: (_ index: Int) async throws -> Void) async throws -> Bool {
        defer { finished = true }
        for (target, wanted) in order.enumerated() {
            try await playRequested(play)
            if isCancelled() { return false }
            guard let from = current.firstIndex(of: wanted), from != target else { continue }
            try await move(from, target)
            current.insert(current.remove(at: from), at: target)
        }
        try await playRequested(play)
        return true
    }

    private func playRequested(_ play: (_ index: Int) async throws -> Void) async throws {
        while let index = requested {
            requested = nil
            guard let position = current.firstIndex(of: order[index]) else { return }
            try await play(position)
        }
    }
}

/// キューを書き換える操作の順番待ち（ルームごと）。並べ替えの途中で別の操作が割り込んで、曲順が崩れないようにする
@MainActor
final class QueueLane {
    /// 最後に頼まれた操作。次の操作はこれが終わってから始める
    var task: Task<Void, Never>?
    /// 進んでいる並べ替え
    var reorder: QueueReorder?
    /// 進んでいる並べ替えが要らなくなる操作（別の曲の再生やシャッフルの切り替え）のたびに増やす
    var generation = 0
    /// 並べ替えを始めるたびに増やす。その前に読み始めたキューの一覧は、古いので使わない
    var revision = 0
}
