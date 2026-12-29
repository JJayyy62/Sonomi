import Foundation

/// Sonos のローカル API の WebSocket（wss://<スピーカー>:1443/websocket/api）につなぎっぱなしにして、
/// 再生状態・曲・音量・グループ・お気に入りの変化を、起きた瞬間に受け取る。
///
/// UPnP の問い合わせ（ポーリング）では分からないこと・遅れることを補う：
/// - 再生位置がミリ秒単位で取れる（UPnP の RelTime は秒未満切り捨て）
/// - 曲の切り替わり・再生/一時停止・音量の変化が、問い合わせを待たずに届く
/// - 次に流れる曲（Sonos のシャッフルや Spotify Connect でも、実際に次に流れる曲）が分かる
///
/// 位置の通知は定期的には来ない（再生状態や曲が変わったときだけ）。間はこちらで時計を進める。
/// 送ったコマンドへの返事は `cmdId` で対応づけ、`cmdId` のない受信は変化の通知として扱う
@MainActor
final class SonosLiveConnection {
    struct PlaybackStatus: Equatable, Sendable {
        var state: TransportState
        var positionMillis: Int?
        var itemID: String?
        var playMode: PlayMode?
    }

    struct Track: Equatable, Sendable {
        var name: String
        var artist: String?
        var album: String?
        var durationMillis: Int?
        var imageURL: URL?
        /// "song:1887715856"（Apple Music）や "spotify:track:…" など
        var objectID: String?
        var serviceID: String?

        /// Apple Music のカタログの曲 ID（歌詞の照合に使う）
        var appleMusicSongID: String? {
            guard serviceID == String(StreamingService.appleMusic.sonosServiceID),
                  let objectID, objectID.hasPrefix("song:") else { return nil }
            let id = objectID.dropFirst("song:".count)
            return id.allSatisfy(\.isNumber) && !id.isEmpty ? String(id) : nil
        }
    }

    struct Metadata: Equatable, Sendable {
        var containerName: String?
        var containerType: String?
        var current: Track?
        var next: Track?
    }

    struct GroupSummary: Equatable, Sendable {
        var id: String
        var name: String
        var coordinatorID: String
        var state: TransportState?
        var playerIDs: [String]
    }

    enum Event {
        case playback(PlaybackStatus, receivedAt: Date)
        case metadata(Metadata)
        case groupVolume(volume: Int, muted: Bool)
        case groups([GroupSummary])
        case favoritesChanged
        case disconnected
    }

    enum LiveError: LocalizedError {
        case notConnected
        case rejected(String?)

        var errorDescription: String? {
            switch self {
            case .notConnected: return "スピーカーに接続していません"
            case .rejected(let reason): return "Sonosが受け付けませんでした" + (reason.map { "（\($0)）" } ?? "")
            }
        }
    }

    var onEvent: ((Event) -> Void)?
    private(set) var isConnected = false
    private(set) var host: String?
    /// 接続先のコーディネーターのスピーカー（RINCON_…）
    private(set) var coordinatorID: String?
    /// 購読しているグループの ID（"RINCON_…:数字"）。グループを組み替えると変わる
    private(set) var groupID: String?

    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<([String: Any], [String: Any]), Error>] = [:]
    private var nextCommandID = 0
    /// 接続のたびに増やす（古い接続の受信や切断の知らせを、新しい接続に混ぜない）
    private var generation = 0

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        session = URLSession(configuration: configuration, delegate: LocalSpeakerTrust(), delegateQueue: nil)
    }

    // MARK: - Connection

    /// コーディネーターにつなぎ、再生・曲・音量・グループ・お気に入りの通知を購読する。
    /// 同じスピーカーにつながっていれば何もしない
    func connect(host: String, coordinatorID: String) async {
        if isConnected, self.host == host, self.coordinatorID == coordinatorID { return }
        disconnect()
        guard LocalSpeakerTrust.isLocalAddress(host),
              let url = URL(string: "wss://\(host):1443/websocket/api") else { return }
        generation += 1
        let current = generation
        var request = URLRequest(url: url)
        request.setValue(SonosLocalAPI.apiKey, forHTTPHeaderField: "X-Sonos-Api-Key")
        request.setValue("v1.api.smartspeaker.audio", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        self.task = task
        self.host = host
        self.coordinatorID = coordinatorID
        task.resume()
        receiveTask = Task { [weak self] in await self?.receiveLoop(task, generation: current) }

        // 最初の返事が来たら、つながったとみなす
        guard let (_, body) = try? await send(namespace: "groups", command: "getGroups", target: ("householdId", "local")),
              generation == current else {
            if generation == current { disconnect() }
            return
        }
        isConnected = true
        let groups = Self.parseGroups(body)
        onEvent?(.groups(groups))
        guard let group = groups.first(where: { $0.coordinatorID == coordinatorID || $0.playerIDs.contains(coordinatorID) })
        else { return }
        await subscribe(groupID: group.id)
        _ = try? await send(namespace: "groups", command: "subscribe", target: ("householdId", "local"))
        _ = try? await send(namespace: "favorites", command: "subscribe", target: ("householdId", "local"))
    }

    func disconnect() {
        generation += 1
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(throwing: LiveError.notConnected) }
        let wasConnected = isConnected
        isConnected = false
        host = nil
        coordinatorID = nil
        groupID = nil
        if wasConnected { onEvent?(.disconnected) }
    }

    /// グループの通知（再生・曲・音量）を購読する。前のグループの購読はやめる
    private func subscribe(groupID: String) async {
        if let old = self.groupID, old != groupID {
            for namespace in ["playback", "playbackMetadata", "groupVolume"] {
                _ = try? await send(namespace: namespace, command: "unsubscribe", target: ("groupId", old))
            }
        }
        self.groupID = groupID
        for namespace in ["playback", "playbackMetadata", "groupVolume"] {
            _ = try? await send(namespace: namespace, command: "subscribe", target: ("groupId", groupID))
        }
    }

    // MARK: - Commands

    /// 再生状態とミリ秒単位の再生位置。測った時刻は送ってから返事が来るまでの真ん中とし、その半分を誤差の幅とする
    func playbackStatus() async -> (status: PlaybackStatus, measuredAt: Date, uncertainty: Double)? {
        guard isConnected, let groupID else { return nil }
        let sent = Date()
        guard let (_, body) = try? await send(namespace: "playback", command: "getPlaybackStatus",
                                              target: ("groupId", groupID)),
              let status = Self.parsePlayback(body) else { return nil }
        let roundTrip = Date().timeIntervalSince(sent)
        return (status, sent.addingTimeInterval(roundTrip / 2), roundTrip / 2)
    }

    /// Sonos のお気に入りを再生する（純正アプリと同じ方法。キューは置き換わる）。
    /// - Parameter favoriteID: お気に入りの番号（UPnP の "FV:2/13" の "13"）
    func loadFavorite(_ favoriteID: String) async throws {
        guard isConnected, let groupID else { throw LiveError.notConnected }
        _ = try await send(namespace: "favorites", command: "loadFavorite", target: ("groupId", groupID),
                           body: ["favoriteId": favoriteID, "playOnCompletion": true, "action": "REPLACE"])
    }

    /// シャッフルとリピートを変える（Spotify Connect では UPnP のキューではなく、こちらで Spotify に伝える）
    func setPlayMode(_ mode: PlayMode) async throws {
        guard isConnected, let groupID else { throw LiveError.notConnected }
        _ = try await send(namespace: "playback", command: "setPlayModes", target: ("groupId", groupID),
                           body: ["playModes": mode.localValue])
    }

    @discardableResult
    private func send(namespace: String, command: String, target: (key: String, value: String),
                      body: [String: Any] = [:]) async throws -> ([String: Any], [String: Any]) {
        guard let task else { throw LiveError.notConnected }
        nextCommandID += 1
        let commandID = "sonomi-\(nextCommandID)"
        let header: [String: Any] = ["namespace": namespace, "command": command, target.key: target.value,
                                     "cmdId": commandID]
        let data = try JSONSerialization.data(withJSONObject: [header, body])
        guard let text = String(data: data, encoding: .utf8) else { throw LiveError.notConnected }
        let result: ([String: Any], [String: Any]) = try await withCheckedThrowingContinuation { continuation in
            pending[commandID] = continuation
            task.send(.string(text)) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.pending.removeValue(forKey: commandID)?.resume(throwing: error) }
            }
            // 返事が来ないまま待ち続けないように
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.pending.removeValue(forKey: commandID)?.resume(throwing: LiveError.notConnected)
            }
        }
        if result.0["success"] as? Bool == false {
            throw LiveError.rejected(result.1["errorCode"] as? String ?? result.1["reason"] as? String)
        }
        return result
    }

    // MARK: - Receiving

    private func receiveLoop(_ task: URLSessionWebSocketTask, generation current: Int) async {
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if generation == current { disconnect() }
                return
            }
            guard generation == current else { return }
            let data: Data?
            switch message {
            case .string(let text): data = text.data(using: .utf8)
            case .data(let raw): data = raw
            @unknown default: data = nil
            }
            guard let data, let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any], array.count >= 2,
                  let header = array[0] as? [String: Any], let body = array[1] as? [String: Any] else { continue }
            handle(header: header, body: body, receivedAt: Date())
        }
    }

    private func handle(header: [String: Any], body: [String: Any], receivedAt: Date) {
        if let commandID = header["cmdId"] as? String, let continuation = pending.removeValue(forKey: commandID) {
            continuation.resume(returning: (header, body))
            return
        }
        // 通知（cmdId がない）。購読しているグループ以外の通知は使わない
        if let groupID = header["groupId"] as? String, groupID != self.groupID { return }
        switch header["type"] as? String {
        case "playbackStatus":
            if let status = Self.parsePlayback(body) { onEvent?(.playback(status, receivedAt: receivedAt)) }
        case "metadataStatus":
            onEvent?(.metadata(Self.parseMetadata(body)))
        case "groupVolume":
            if let volume = body["volume"] as? Int {
                onEvent?(.groupVolume(volume: volume, muted: body["muted"] as? Bool ?? false))
            }
        case "groups":
            let groups = Self.parseGroups(body)
            onEvent?(.groups(groups))
            // グループを組み替えるとグループ ID が変わるので、購読し直す
            if let coordinatorID,
               let group = groups.first(where: { $0.coordinatorID == coordinatorID || $0.playerIDs.contains(coordinatorID) }),
               group.id != groupID {
                Task { await self.subscribe(groupID: group.id) }
            }
        case "versionChanged":
            if header["namespace"] as? String == "favorites" { onEvent?(.favoritesChanged) }
        case "groupCoordinatorChanged":
            // グループがなくなった・コーディネーターが替わった。グループの一覧を取り直して購読し直す
            Task {
                guard let (_, body) = try? await self.send(namespace: "groups", command: "getGroups",
                                                           target: ("householdId", "local")) else { return }
                self.handle(header: ["type": "groups"], body: body, receivedAt: Date())
            }
        default:
            break
        }
    }

    // MARK: - Parsing

    nonisolated static func transportState(_ value: String?) -> TransportState? {
        switch value {
        case "PLAYBACK_STATE_PLAYING": return .playing
        case "PLAYBACK_STATE_PAUSED": return .paused
        case "PLAYBACK_STATE_IDLE": return .stopped
        case "PLAYBACK_STATE_BUFFERING": return .transitioning
        default: return nil
        }
    }

    private static func parsePlayback(_ body: [String: Any]) -> PlaybackStatus? {
        guard let state = transportState(body["playbackState"] as? String) else { return nil }
        return PlaybackStatus(state: state, positionMillis: (body["positionMillis"] as? NSNumber)?.intValue,
                              itemID: body["itemId"] as? String,
                              playMode: (body["playModes"] as? [String: Any]).map(PlayMode.init(local:)))
    }

    nonisolated static func parseTrack(_ item: Any?) -> Track? {
        guard let track = (item as? [String: Any])?["track"] as? [String: Any],
              let name = track["name"] as? String, !name.isEmpty else { return nil }
        let id = track["id"] as? [String: Any]
        return Track(name: name,
                     artist: (track["artist"] as? [String: Any])?["name"] as? String,
                     album: (track["album"] as? [String: Any])?["name"] as? String,
                     durationMillis: (track["durationMillis"] as? NSNumber)?.intValue,
                     imageURL: (track["imageUrl"] as? String).flatMap(URL.init(string:)),
                     objectID: id?["objectId"] as? String,
                     serviceID: id?["serviceId"] as? String)
    }

    private static func parseMetadata(_ body: [String: Any]) -> Metadata {
        let container = body["container"] as? [String: Any]
        return Metadata(containerName: container?["name"] as? String,
                        containerType: container?["type"] as? String,
                        current: parseTrack(body["currentItem"]),
                        next: parseTrack(body["nextItem"]))
    }

    nonisolated static func parseGroups(_ body: [String: Any]) -> [GroupSummary] {
        (body["groups"] as? [[String: Any]] ?? []).compactMap { group in
            guard let id = group["id"] as? String, let coordinator = group["coordinatorId"] as? String else { return nil }
            return GroupSummary(id: id, name: group["name"] as? String ?? "", coordinatorID: coordinator,
                                state: transportState(group["playbackState"] as? String),
                                playerIDs: group["playerIds"] as? [String] ?? [])
        }
    }
}
