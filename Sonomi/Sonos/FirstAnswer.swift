import Foundation

private enum AnswerEvent<Value: Sendable>: Sendable {
    case answered(String, Value?)
    /// その番号の相手に聞いてから、決めた時間が過ぎた
    case waited(Int)
}

/// 前から順に問い合わせ、最初に得られた答えを返す（どこからも得られなければ nil）。
/// 返事がないまま `stagger` が過ぎたら、待ち続けながら次にも問い合わせる。
/// 覚えているアドレスに、もう使われていないものが混ざっていても、時間切れまで待たされないようにする
func firstAnswer<Value: Sendable>(
    from hosts: [String], stagger: Duration,
    ask: @escaping @Sendable (String) async -> Value?
) async -> (host: String, value: Value)? {
    await withTaskGroup(of: AnswerEvent<Value>.self) { group in
        var asked = 0
        var waiting = 0

        func askNext() {
            guard asked < hosts.count else { return }
            let host = hosts[asked]
            asked += 1
            waiting += 1
            let turn = asked
            group.addTask { .answered(host, await ask(host)) }
            guard asked < hosts.count else { return }
            group.addTask {
                try? await Task.sleep(for: stagger)
                return .waited(turn)
            }
        }

        askNext()
        while waiting > 0, let event = await group.next() {
            switch event {
            case .answered(let host, let value?):
                group.cancelAll()
                return (host, value)
            case .answered(_, nil):
                waiting -= 1
                askNext()
            case .waited(let turn):
                // すでに次へ進んでいれば何もしない
                if turn == asked { askNext() }
            }
        }
        group.cancelAll()
        return nil
    }
}
