import Accessibility
import Foundation
import Observation
import SwiftUI

/// 最新値だけを順番に送る（音量ドラッグ・回転ジェスチャー用）
@MainActor
final class LatestValueSender {
    private var pending: Int?
    private var sending = false
    private let send: @MainActor (Int) async throws -> Void

    init(_ send: @escaping @MainActor (Int) async throws -> Void) {
        self.send = send
    }

    func submit(_ value: Int) {
        pending = value
        guard !sending else { return }
        sending = true
        Task {
            while let value = self.pending {
                self.pending = nil
                try? await self.send(value)
            }
            self.sending = false
        }
    }
}

enum EnqueueMode {
    case next, end
}

@Observable @MainActor
final class SonosStore {
    static let shared = SonosStore()

    enum ConnectionState: Equatable {
        case searching, connected, unreachable
    }

    private enum Keys {
        static let selected = "selectedCoordinator"
        static let hosts = "knownHosts"
        /// 旧バージョンの Apple Music 用キー（そのまま Apple Music の手動指定として使う）
        static let serialOverride = "appleMusicSerialOverride"
        static func serialOverride(_ service: StreamingService) -> String {
            service == .appleMusic ? serialOverride : "serialOverride.\(service.rawValue)"
        }
    }

    // MARK: Topology

    private(set) var groups: [SonosGroup] = []
    /// ルームのスピーカーの ID ごとの、バッテリーの残量（Roam・Move だけ）
    private(set) var batteries: [String: [SpeakerBattery]] = [:]
    @ObservationIgnored private var batteryAnswers: [String: (reading: SpeakerBattery.Reading, date: Date)] = [:]
    private(set) var connection: ConnectionState = .searching
    private(set) var selectedCoordinatorID: String? = UserDefaults.standard.string(forKey: Keys.selected)
    private(set) var knownHosts: [String] = UserDefaults.standard.stringArray(forKey: Keys.hosts) ?? []

    var selectedGroup: SonosGroup? {
        guard !groups.isEmpty else { return nil }
        if let id = selectedCoordinatorID {
            if let group = groups.first(where: { $0.coordinator.uuid == id }) { return group }
            if let group = groups.first(where: { $0.contains(id) }) { return group }
        }
        return groups.first
    }

    var allSpeakers: [SonosSpeaker] {
        groups.flatMap(\.members).sorted { $0.roomName.localizedStandardCompare($1.roomName) == .orderedAscending }
    }

    var artworkHost: String? { selectedGroup?.coordinator.host }

    // MARK: Playback state

    private(set) var track: TrackInfo?
    private(set) var transportState: TransportState = .stopped
    private(set) var playMode = PlayMode()
    private(set) var groupVolume = 0
    private(set) var groupMuted = false
    private(set) var memberVolumes: [String: Int] = [:]
    private(set) var queue: [DIDLItem] = []
    private(set) var currentTrackNumber = 0
    private(set) var mediaInfo: MediaInfo?
    private(set) var quality: AudioQuality?
    /// 再生中の曲の、端末の言語での表記（Sonos がローマ字で返す日本の曲名など）。なければ nil
    private(set) var trackNames: TrackNames?
    /// 再生中の曲の高解像度アートワーク（Apple のカタログの 1200×1200）。見つからなければ nil
    private(set) var highResArtworkURL: URL?
    /// 再生中の曲が Explicit（E マーク）か。Apple のカタログで照合できた曲だけ分かる
    var isExplicit: Bool { pendingTrack?.isExplicit ?? catalogExplicit }
    private var catalogExplicit = false
    /// 再生中の曲の Apple Music のページ（Apple のカタログで照合できた曲だけ分かる）
    private var catalogSongURL: URL?
    /// Spotify Connect で再生中のときの情報（次の曲は Spotify が決め、Sonos のキューは使われない）
    private(set) var spotifyConnect: SpotifyConnectInfo?

    struct SpotifyConnectInfo: Equatable {
        var contextName: String?
        /// 1曲だけを再生した（アルバムやプレイリストではない）。次からは Spotify のおすすめが流れる
        var singleTrack: Bool
        var nextName: String?
        var nextArtist: String?
        var nextImageURL: URL?
    }
    /// グループごとの再生状態と再生中の曲（コーディネーターの UUID ごと。ほかのグループも含む）
    private(set) var groupPlayback: [String: GroupPlayback] = [:]

    struct GroupPlayback: Equatable {
        var state: TransportState?
        var title: String?
        var artist: String?
        var artworkURL: URL?
        /// 日本語表記をカタログで調べるときの手がかり。届いた表記のままでよければ nil
        var localizationQuery: SongQuery?
    }
    private(set) var favorites: [DIDLItem] = []
    private(set) var sleepTimerRemaining: Int?
    private(set) var crossfade = false
    /// サービスごとに自動検出した Sonos のアカウント番号
    private(set) var detectedSerials: [StreamingService: Int] = [:]
    /// Sonos に登録されていると分かったサービス（アカウント一覧・お気に入り・キューから推定）
    private(set) var linkedServices: Set<StreamingService> = []
    private(set) var toast: String?
    /// 追加できたことの知らせに付けるアイコン（SF Symbols）。ほかの知らせでは nil
    private(set) var toastSymbol: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Sonos プレイリストを保存するたびに増える（開いている一覧を読み直すため）
    private(set) var sonosPlaylistsRevision = 0
    /// 「次に再生」「最後に追加」が成功するたびに増える（感触を返すため）
    private(set) var queueAdditions = 0
    let lyrics = LyricsStore()

    private var positionSeconds: Double = 0
    private var positionDate = Date()
    /// 再生中の「再生位置 − 時刻」が入る幅（時刻は timeIntervalSinceReferenceDate）。
    /// Sonos は再生位置を秒未満切り捨てで返すので、1 回の問い合わせでは 1 秒の幅しか分からない。
    /// 問い合わせのたびにその幅を重ねて絞り込み、秒未満の位置を推定する（nil は手がかりなし）
    @ObservationIgnored private var phaseRange: ClosedRange<Double>?
    /// 直近の再生位置の問い合わせで、送ってから Sonos が測るまでにかかったとみなした時間（往復の半分）
    @ObservationIgnored private var positionLatency = 0.025

    var isPlaying: Bool { transportState == .playing || transportState == .transitioning }
    var isPlayingQueue: Bool { mediaInfo?.currentURI.hasPrefix("x-rincon-queue:") ?? false }
    var duration: Double { track?.duration ?? 0 }

    /// 今の曲の共有リンク。曲を飛ばしている途中は、前の曲のリンクを渡さないように nil にする
    var shareURL: URL? {
        guard pendingTrack == nil, let track else { return nil }
        let live = liveMetadata?.current
        return TrackShareLink.url(uri: track.uri, liveObjectID: live?.name == track.title ? live?.objectID : nil,
                                  catalogURL: catalogSongURL,
                                  region: Locale.current.region?.identifier)
    }

    /// 今の曲が、どのサービスのどの曲か（アルバム・アーティストのページを開くため）。ラジオなどでは nil
    var catalogSong: CatalogSong? {
        guard pendingTrack == nil, let track, track.kind == .track else { return nil }
        let live = liveMetadata?.current
        return CatalogSong(uri: track.uri, liveObjectID: live?.name == track.title ? live?.objectID : nil,
                           catalogURL: catalogSongURL)
    }

    /// 今の曲を、ライブラリやプレイリストに足すときに使う形にしたもの
    var catalogContent: ServiceContent? {
        catalogSong.map { .song($0.service, id: $0.id, title: displayTitle ?? "") }
    }

    /// 画面に出す曲名・アーティスト名・アルバム名（日本語表記が見つかればそれを使う）
    var displayTitle: String? { pendingTrack?.title ?? trackNames?.title ?? track?.title }
    var displayArtist: String? { pendingTrack?.artist ?? trackNames?.artist ?? track?.artist }
    var displayAlbum: String? { trackNames?.album ?? track?.album }
    /// 画面に出すアートワーク。Sonos が渡す画像は 400×400 なので、高解像度版が見つかればそちらを使う
    var displayArtworkURL: URL? { pendingTrack?.artworkURL ?? highResArtworkURL ?? track?.artworkURL }

    /// 前の曲・次の曲へ移る操作をしてから Sonos の曲が実際に替わるまで、先に画面に出しておく曲。
    /// 替わるのを待ってから画像を取りに行くと、操作してからジャケットが替わるまでが長い
    private(set) var pendingTrack: PendingTrack?

    struct PendingTrack: Equatable {
        /// キューの何番目か（1 から）。分からなければ nil
        var trackNumber: Int?
        var title: String
        var artist: String
        var artworkURL: URL?
        var isExplicit = false
    }

    /// 再生位置（ポーリングの間はローカルで補間する）
    func position(at date: Date = Date()) -> Double {
        var value = positionSeconds
        if transportState == .playing { value += date.timeIntervalSince(positionDate) }
        if duration > 0 { value = min(value, duration) }
        return max(0, value)
    }

    /// サービスの再生に使うアカウント（手動指定 → 自動検出 → 既定値の順）
    func account(for service: StreamingService) -> ServiceAccount {
        let override = UserDefaults.standard.integer(forKey: Keys.serialOverride(service))
        let serial = override > 0 ? override : (detectedSerials[service] ?? 1)
        return ServiceAccount(serial: serial, desc: serviceDescs[service] ?? service.defaultDesc)
    }

    static func serialOverrideKey(_ service: StreamingService) -> String { Keys.serialOverride(service) }

    /// 再生中の曲がどのサービスのものか
    var currentService: StreamingService? {
        guard let track else { return nil }
        return StreamingService.detect(in: track.uri) ?? StreamingService.detect(in: track.rawMetadata)
    }

    /// 再生中の音楽の取得元（AirPlay で送られている場合も含む）
    var currentSource: PlaybackSource? {
        guard let track else { return nil }
        if let source = PlaybackSource.detect(uri: track.uri) ?? PlaybackSource.detect(uri: mediaInfo?.currentURI ?? "") {
            return source
        }
        return currentService.map(PlaybackSource.service)
    }

    // MARK: Internal bookkeeping

    @ObservationIgnored private let discovery = SonosDiscovery()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// アプリが閉じている間、問い合わせを止めている
    @ObservationIgnored private var suspended = false
    /// アプリが裏にいる（ロック画面の表示のために動き続けている）。この間は歌詞を探さない
    @ObservationIgnored private(set) var isInBackground = false
    /// 裏にいる間に曲が変わり、歌詞を探すのを後回しにした
    @ObservationIgnored private var lyricsDeferred = false
    @ObservationIgnored private var failureCount = 0
    @ObservationIgnored private var seekLockUntil = Date.distantPast
    @ObservationIgnored private var stateLockUntil = Date.distantPast
    @ObservationIgnored private var modeLockUntil = Date.distantPast
    @ObservationIgnored private var volumeLockUntil = Date.distantPast
    @ObservationIgnored private var memberVolumeLocks: [String: Date] = [:]
    @ObservationIgnored private var needsVolumeSnapshot = true
    @ObservationIgnored private var memberSenders: [String: LatestValueSender] = [:]
    @ObservationIgnored private var deviceCache: [String: DeviceDescription] = [:]
    @ObservationIgnored private var serviceDescs: [StreamingService: String] = [:]
    @ObservationIgnored private var didInitialLoad = false
    /// 曲の始まり・再生再開の直後に音質を続けて確認する処理（次の曲に変わったら打ち切る）
    @ObservationIgnored private var startQualityTask: Task<Void, Never>?
    @ObservationIgnored private var groupVolumeSender: LatestValueSender!
    /// ローカル API の WebSocket（変化をすぐ受け取り、再生位置をミリ秒単位で取る）
    @ObservationIgnored private let live = SonosLiveConnection()
    @ObservationIgnored private var liveConnectTask: Task<Void, Never>?
    /// WebSocket で最後に届いた、再生中の曲（キューの何番目か）と曲名・次の曲
    @ObservationIgnored private var liveItemID: String?
    @ObservationIgnored private var liveMetadata: SonosLiveConnection.Metadata?
    /// WebSocket につながっている間の問い合わせの間隔（秒）。変化は通知で届くので、問い合わせは念のための確認だけ
    private static let livePollInterval: Double = 3

    private init() {
        groupVolumeSender = LatestValueSender { [weak self] value in
            guard let self, let client = self.coordinatorClient else { return }
            if self.needsVolumeSnapshot {
                self.needsVolumeSnapshot = false
                try? await client.snapshotGroupVolume()
            }
            try await client.setGroupVolume(value)
        }
        live.onEvent = { [weak self] event in self?.handleLive(event) }
    }

    private var coordinatorClient: SOAPClient? {
        selectedGroup.map { SOAPClient(host: $0.coordinator.host) }
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        discovery.onHostFound = { [weak self] host in self?.discovered(host) }
        discovery.start()
        startPolling()
    }

    func resume() {
        guard started, suspended else { return }
        suspended = false
        discovery.start()
        startPolling()
        connectLive()
    }

    func suspend() {
        guard started, !suspended else { return }
        suspended = true
        pollTask?.cancel()
        pollTask = nil
        discovery.stop()
        liveConnectTask?.cancel()
        liveConnectTask = nil
        live.disconnect()
    }

    /// アプリが裏に回った。ロック画面の表示のために動き続けるときも、歌詞と翻訳は前に出てくるまで探さない
    /// （見ない曲のために Gemini の回数を使わないように）
    func enterBackground() {
        isInBackground = true
    }

    func enterForeground() {
        isInBackground = false
        resume()
        if lyricsDeferred {
            lyricsDeferred = false
            if let track { loadLyrics(for: track) }
        }
    }

    /// ロック画面のボタンで操作する前に呼ぶ。アプリが止まっていた・裏で起動されたばかりのときは、つなぎ直す
    func prepareForRemoteCommand() async {
        if !started {
            start()
        } else {
            resume()
        }
        if selectedGroup == nil { await refreshTopology() }
    }

    /// ルームは分かっているのに、スピーカーが応答しなくなった
    var isUnreachable: Bool { connection == .unreachable && !groups.isEmpty }

    /// スピーカーを探し直し、つながったら今の状態を読み直す
    func reconnect() async {
        discovery.stop()
        discovery.start()
        await refreshTopology()
        await refreshNow()
    }

    func rediscover() {
        discovery.stop()
        discovery.start()
        Task { await refreshTopology() }
    }

    func addManualHost(_ input: String) async -> Bool {
        let host = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return false }
        guard let found = try? await SOAPClient(host: host).zoneGroups(), !found.groups.isEmpty else {
            show(message: "\(host) にSonosスピーカーが見つかりませんでした")
            return false
        }
        remember(host)
        applyTopology(found.groups, batteries: found.batteries)
        return true
    }

    private func discovered(_ host: String) {
        remember(host)
        let known = groups.contains { $0.members.contains { $0.host == host } }
        if !known { Task { await refreshTopology(preferring: host) } }
    }

    private func remember(_ host: String) {
        guard !knownHosts.contains(host) else { return }
        knownHosts = Array(([host] + knownHosts).prefix(12))
        UserDefaults.standard.set(knownHosts, forKey: Keys.hosts)
    }

    // MARK: - Polling

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                // WebSocket につながっている間は 3 秒ごとなので、毎回すべて確かめる
                let isLive = self.live.isConnected
                await self.poll(includeSlow: isLive || tick % 3 == 0, includeTopology: tick % (isLive ? 10 : 15) == 0)
                if !isLive, tick % 10 == 5 { self.connectLive() }
                tick &+= 1
                try? await Task.sleep(for: .seconds(self.nextPollDelay()))
            }
        }
    }

    /// 今の再生状態と曲をすぐ読み直す（ロック画面のボタンで裏で起こされたときに使う）
    func refreshNow() async {
        await pollImmediately()
    }

    private func pollImmediately() async {
        await poll(includeSlow: true, includeTopology: false)
    }

    private func poll(includeSlow: Bool, includeTopology: Bool) async {
        if groups.isEmpty {
            if includeSlow { await refreshTopology() }
            return
        }
        if includeTopology { await refreshTopology() }
        guard let group = selectedGroup else { return }
        let client = SOAPClient(host: group.coordinator.host)

        do {
            async let positionRequest = client.timedPositionInfo()
            async let stateRequest = client.transportState()
            // ミリ秒単位の再生位置（WebSocket につながっていなければ nil）
            async let preciseRequest = live.playbackStatus()
            let timed = try await positionRequest
            let state = try await stateRequest
            let precise = await preciseRequest
            if includeSlow || mediaInfo == nil { await pollSlow(client: client, group: group) }
            guard group.coordinator.uuid == selectedGroup?.coordinator.uuid else { return }
            apply(position: timed.info, measuredAt: timed.measuredAt, uncertainty: timed.uncertainty,
                  precise: precise, state: state, group: group)
            if spotifyConnect != nil, let mode = precise?.status.playMode { apply(liveMode: mode) }
            failureCount = 0
            if connection != .connected { connection = .connected }
        } catch {
            failureCount += 1
            if failureCount >= 3 {
                connection = .unreachable
                if failureCount % 3 == 0 { await refreshTopology() }
            }
        }
    }

    /// WebSocket で届いた再生モード。操作した直後は、古い値で戻さない
    private func apply(liveMode mode: PlayMode) {
        if Date() >= modeLockUntil, mode != playMode { playMode = mode }
    }

    private func pollSlow(client: SOAPClient, group: SonosGroup) async {
        // 問い合わせどうしは関係しないので同時に送り（1 つずつ待つと、その分だけ再生位置の反映が遅れる）、
        // 結果は 1 つずつ順に反映する
        let current = track
        // Spotify Connect のシャッフル・リピートは、WebSocket で届く値を使う
        let checksMode = Date() >= modeLockUntil && !(spotifyConnect != nil && live.isConnected)
        // WebSocket につながっていれば、音量の変化は通知で届く
        let checksVolume = Date() >= volumeLockUntil && !live.isConnected
        async let mediaRequest = try? client.mediaInfo()
        async let modeRequest: PlayMode? = checksMode ? try? client.playMode() : nil
        async let volumeRequest: Int? = checksVolume ? try? client.groupVolume() : nil
        async let muteRequest: Bool? = checksVolume ? try? client.groupMute() : nil
        async let theaterRequest: AudioQuality? = current?.kind == .tv ? homeTheaterQuality(group) : nil
        async let reportedRequest: SonosLocalAPI.CurrentTrack? = current.map { $0.kind != .tv } == true
            ? SonosLocalAPI.shared.currentTrack(host: group.coordinator.host) : nil

        if let media = await mediaRequest {
            let countChanged = media.numberOfTracks != mediaInfo?.numberOfTracks
            if media != mediaInfo { mediaInfo = media }
            if countChanged && isPlayingQueue { Task { await refreshQueue() } }
        }
        // 問い合わせている間に操作された値は、古い値で戻さない
        if let mode = await modeRequest, Date() >= modeLockUntil, mode != playMode {
            playMode = mode
        }
        if let volume = await volumeRequest, Date() >= volumeLockUntil, volume != groupVolume {
            groupVolume = volume
        }
        if let muted = await muteRequest, muted != groupMuted { groupMuted = muted }
        if track?.kind == .tv, current?.kind == .tv, let q = await theaterRequest, q != quality {
            quality = q
        } else if let current, current.kind != .tv {
            let identity = current.identity
            let reported = await reportedRequest
            guard self.track?.identity == identity else { return }
            // 曲の始まりはステレオ（Lossless）で届き、少したってから Dolby Atmos に切り替わることがある。
            // 再生中はスピーカーが報告する品質を見続けて、変わったら表示も合わせる
            if isPlaying, let q = reported?.quality, let latest = AudioQualityDetector.fromSonos(q), latest != quality {
                quality = latest
            }
            updateSpotifyConnect(reported)
        } else {
            updateSpotifyConnect(nil)
        }
    }

    private func updateSpotifyConnect(_ reported: SonosLocalAPI.CurrentTrack?) {
        guard let reported, reported.isSpotifyConnect else {
            if spotifyConnect != nil { spotifyConnect = nil }
            return
        }
        let type = reported.containerType ?? ""
        let info = SpotifyConnectInfo(
            contextName: reported.containerName,
            singleTrack: !(type.contains("album") || type.contains("playlist") || type.contains("artist")),
            nextName: reported.nextName, nextArtist: reported.nextArtist, nextImageURL: reported.nextImageURL)
        if info != spotifyConnect { spotifyConnect = info }
    }

    private func apply(position: PositionInfo, measuredAt: Date, uncertainty: Double,
                       precise: (status: SonosLiveConnection.PlaybackStatus, measuredAt: Date, uncertainty: Double)?,
                       state: TransportState, group: SonosGroup) {
        let previousState = transportState
        if Date() >= stateLockUntil, state != transportState { transportState = state }

        let newTrack = trackInfo(position: position, host: group.coordinator.host)
        let changed = newTrack?.identity != track?.identity
        if newTrack != track { track = newTrack }
        if currentTrackNumber != position.trackNumber { currentTrackNumber = position.trackNumber }
        // 先に出しておいた曲に替わったら、本当の曲の情報に切り替える。続けて飛ばしている途中の曲では切り替えない
        let arrived = pendingTrack.map { $0.trackNumber.map { $0 == position.trackNumber } ?? changed } ?? false

        if Date() >= seekLockUntil {
            let restart = changed || previousState != transportState
            // ミリ秒単位の位置が取れていて、秒単位の位置と食い違っていなければ（別の曲の値でなければ）そちらを使う
            if let precise, let millis = precise.status.positionMillis,
               abs(Double(millis) / 1000 - position.position - 0.5) < 1.5 {
                reanchor(reported: Double(millis) / 1000, resolution: 0.001, measuredAt: precise.measuredAt,
                         uncertainty: precise.uncertainty, restart: restart)
            } else {
                reanchor(reported: position.position, measuredAt: measuredAt, uncertainty: uncertainty,
                         restart: restart)
            }
        }
        defer { if arrived { pendingTrack = nil } }
        if changed {
            trackDidChange()
        } else if previousState != .playing, transportState == .playing, let track {
            // 一時停止から再生を再開したときも、始まりと同じように音質を確かめ直す
            checkQualityAtStart(track, group: group)
        }
    }

    /// 曲の情報を作るのに使った値（再生位置を除く）。毎秒の問い合わせで同じなら、メタデータを解析し直さない
    private struct TrackInputs: Equatable {
        var position: PositionInfo
        var media: MediaInfo?
        var host: String
    }
    @ObservationIgnored private var lastTrack: (inputs: TrackInputs, track: TrackInfo?)?

    /// 再生中の曲の情報。曲の情報は再生位置（`PositionInfo.position`）を使わないので、
    /// それ以外が前回と同じなら前回の結果をそのまま使う（メタデータの XML を毎秒 2 回解析しないため）
    private func trackInfo(position: PositionInfo, host: String) -> TrackInfo? {
        var key = position
        key.position = 0
        let inputs = TrackInputs(position: key, media: mediaInfo, host: host)
        if let lastTrack, lastTrack.inputs == inputs { return lastTrack.track }
        let track = TrackInfo.make(position: position, media: mediaInfo, host: host)
        lastTrack = (inputs, track)
        return track
    }

    /// 問い合わせで届いた再生位置から、今の再生位置を推定し直す。
    ///
    /// Sonos は再生位置を秒未満切り捨てで返す（1:23.8 も 1:23）。届いた値に合わせるだけだと、
    /// 表示は本当の位置より最大 1 秒遅れる。そこで、届いた値から分かる「この時刻に N〜N+1 秒のどこか」という幅を
    /// 問い合わせのたびに重ねて絞り込み、その真ん中を今の位置とする。次の問い合わせは秒の切り替わりを狙って送るので
    /// （`nextPollDelay`）、幅は数回で 0.05 秒ほどまで狭まる。測った時刻は問い合わせの行きと帰りの真ん中で、
    /// 通信にかかった時間の分も遅れない。
    ///
    /// ローカル API の WebSocket からはミリ秒単位の位置が届く（`resolution` が 0.001）。そのときは 1 回で幅が
    /// 通信の往復ぶんまで狭まるので、絞り込みを待たずに正しい位置になる。
    /// - Parameter resolution: 届いた値の細かさ（UPnP の RelTime は 1 秒、WebSocket は 0.001 秒）
    /// - Parameter restart: 曲が変わった・再生状態が変わったなど、これまでの手がかりが使えないとき
    private func reanchor(reported: Double, resolution: Double = 1, measuredAt: Date, uncertainty: Double,
                          restart: Bool) {
        guard transportState == .playing else {
            // 止まっている間は位置が進まない。今の値が届いた秒の中なら、秒未満を切り捨てた値で戻さない
            phaseRange = nil
            let current = position()
            if current < reported || current >= reported + max(resolution, 0.05) {
                positionSeconds = reported
                positionDate = measuredAt
            }
            return
        }
        positionLatency = uncertainty
        let time = measuredAt.timeIntervalSinceReferenceDate
        let sample = (reported - time - uncertainty)...(reported + resolution - time + uncertainty)
        var range = sample
        if !restart, let previous = phaseRange {
            // 少しの時計のずれや測り違いで食い違っても位置が跳ばないよう、前の幅を少し広げてから重ねる
            let widened = (previous.lowerBound - 0.003)...(previous.upperBound + 0.003)
            if let overlap = intersection(widened, sample) {
                range = overlap
            } else if let nearby = intersection((widened.lowerBound - 0.3)...(widened.upperBound + 0.3), sample) {
                range = nearby
            }
            // それでも重ならないのは、ほかのアプリで位置を変えたときなど。届いた値だけで推定し直す
        }
        phaseRange = range
        let phase = (range.lowerBound + range.upperBound) / 2
        positionSeconds = phase + time
        positionDate = measuredAt
    }

    /// 次の問い合わせまでの待ち時間（ふだんは 1 秒）。
    /// 再生中で秒未満の位置がまだ絞り込めていなければ、推定した位置がちょうど秒の切り替わりになる時刻に
    /// Sonos が測るよう 0.5〜1.5 秒の間で合わせる。届く値が N か N−1 かで、推定の幅がほぼ半分になる
    private func nextPollDelay() -> Double {
        // WebSocket からはミリ秒単位の位置が届き、変化も通知で届くので、秒の切り替わりを狙う必要はない
        if live.isConnected { return Self.livePollInterval }
        // 裏にいる間は秒未満の位置はいらない（ロック画面の表示は 1.5 秒以内のずれなら書き換えない）
        if isInBackground { return 3 }
        guard transportState == .playing, Date() >= seekLockUntil, let range = phaseRange,
              range.upperBound - range.lowerBound > 0.04 else { return 1 }
        let phase = (range.lowerBound + range.upperBound) / 2
        let position = phase + Date().timeIntervalSinceReferenceDate + 0.5 + positionLatency
        return 0.5 + (position.rounded(.up) - position)
    }

    private func intersection(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> ClosedRange<Double>? {
        let lower = max(a.lowerBound, b.lowerBound), upper = min(a.upperBound, b.upperBound)
        return lower <= upper ? lower...upper : nil
    }

    private func trackDidChange() {
        quality = nil
        // 前後の曲として調べてあれば、すぐに出す
        let prepared = track.flatMap { preparedDetails[Self.detailsKey(uri: $0.uri)] }
        trackNames = prepared?.names
        highResArtworkURL = prepared?.artworkURL
        catalogExplicit = prepared?.isExplicit ?? false
        catalogSongURL = prepared?.songURL
        prepareNeighbors()
        guard let track, let group = selectedGroup else {
            lyrics.clear()
            return
        }
        if isInBackground {
            lyricsDeferred = true
        } else {
            loadLyrics(for: track)
        }
        learnAccounts(from: [track.uri, track.rawMetadata])
        checkQualityAtStart(track, group: group)
        localizeNames(track)
        loadCatalogDetails(track)
    }

    private func loadLyrics(for track: TrackInfo) {
        switch track.kind {
        case .track, .radio:
            // 歌詞は日本語表記でも探す（`TrackNameLocalizer.alternateNames`）。照合はカタログの曲 ID で行う
            lyrics.load(track.songQuery)
            scheduleLyricsPrefetch(after: track)
        case .tv, .lineIn:
            lyrics.clear()
        }
    }

    @ObservationIgnored private var lyricsPrefetchTask: Task<Void, Never>?
    /// 次の曲の歌詞を先読みし始めるまで、いまの曲を聴いている長さ（秒）。次々に飛ばす曲まで先読みしないように
    private static let lyricsPrefetchDelay: Double = 20

    /// 次に流れる曲の歌詞を先に探しておく（曲が変わったときに、待たずに歌詞を出せるように）。
    ///
    /// 次の曲は、WebSocket で Sonos が知らせてくる「実際に次に流れる曲」を先に使う。
    /// Sonos のシャッフルモードや Spotify Connect のように、キューの並びからは次の曲が分からないときも先読みできる。
    /// 分からなければ、キューの並びで次の曲を使う
    private func scheduleLyricsPrefetch(after track: TrackInfo) {
        lyricsPrefetchTask?.cancel()
        let identity = track.identity
        lyricsPrefetchTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lyricsPrefetchDelay))
            guard let self, !Task.isCancelled, self.track?.identity == identity, !self.isInBackground else { return }
            if let next = self.liveNextTrack?.songQuery ?? self.nextQueueItem?.songQuery { self.lyrics.prefetch(next) }
        }
    }

    /// WebSocket で知らされた次の曲。知らせが今の曲についてのもの（曲名が同じ）のときだけ使う
    private var liveNextTrack: SonosLiveConnection.Track? {
        guard live.isConnected, let metadata = liveMetadata, let next = metadata.next,
              let current = metadata.current, let track, current.name == track.title else { return nil }
        // 1 曲リピートでは同じ曲がまた流れるので、先読みはいらない
        guard playMode.repeatMode != .one else { return nil }
        return next
    }

    /// キューで次に流れる曲。Sonos のシャッフルモード（順番が分からない）、1 曲リピートのときは nil
    private var nextQueueItem: DIDLItem? {
        guard isPlayingQueue, !playMode.shuffle, playMode.repeatMode != .one, currentTrackNumber > 0,
              !queue.isEmpty else { return nil }
        var index = currentTrackNumber  // currentTrackNumber は 1 から数えるので、これが次の曲の位置
        if index >= queue.count {
            guard playMode.repeatMode == .all else { return nil }
            index = 0
        }
        let item = queue[index]
        guard !item.isContainer, !item.title.isEmpty else { return nil }
        return item
    }

    // MARK: - Neighboring tracks

    /// 前後の曲について先に調べておいた、画面に出す情報
    private struct PreparedDetails {
        var artworkURL: URL?
        var names: TrackNames?
        var isExplicit: Bool
        var songURL: URL?
    }
    /// 鍵は曲の URI（`detailsKey`）
    @ObservationIgnored private var preparedDetails: [String: PreparedDetails] = [:]
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTimeout: Task<Void, Never>?
    /// 曲が替わったという知らせがこの時間（秒）来なければ、先に出した曲を取り下げる
    private static let pendingLifetime: Double = 5

    /// URI の後ろの ?sid=…&flags=… は、同じ曲でもキューと再生中で違うことがあるので、鍵に入れない
    private static func detailsKey(uri: String) -> String {
        AppleMusicSonos.catalogSongID(in: uri)
            ?? uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
    }

    /// Apple Music の曲は曲 ID なので、その曲が始まったときの URI の鍵と同じになる
    private static func detailsKey(_ track: SonosLiveConnection.Track) -> String? { track.appleMusicSongID ?? track.objectID }

    /// キューで `number` 番目の曲から見た、次（+1）・前（−1）の曲とその番号。
    /// Sonos のシャッフルモード（順番が分からない）、1 曲リピートのときは nil
    private func queueNeighbor(of number: Int, offset: Int) -> (item: DIDLItem, number: Int)? {
        guard isPlayingQueue, !playMode.shuffle, playMode.repeatMode != .one, queue.count > 1,
              queue.indices.contains(number - 1) else { return nil }
        var index = number - 1 + offset
        if !queue.indices.contains(index) {
            guard playMode.repeatMode == .all else { return nil }
            index = (index + queue.count) % queue.count
        }
        let item = queue[index]
        return item.isContainer || item.title.isEmpty ? nil : (item, index + 1)
    }

    /// 前後の曲のジャケットを先に読み込み、高解像度版と日本語表記も調べておく
    private func prepareNeighbors() {
        prepareTask?.cancel()
        guard !isInBackground, let host = selectedGroup?.coordinator.host else { return }
        let items = [1, -1].compactMap { queueNeighbor(of: currentTrackNumber, offset: $0)?.item }
        let liveNextArtwork = queueNeighbor(of: currentTrackNumber, offset: 1) == nil ? liveNextTrack?.imageURL : nil
        prepareTask = Task {
            for url in items.map({ $0.artworkURL(host: host) }) + [liveNextArtwork] {
                guard !Task.isCancelled else { return }
                if let url { _ = await ImageLoader.shared.image(for: url) }
            }
            // カタログへの問い合わせは回数に限りがあるので、次々に飛ばしている間は調べない
            try? await Task.sleep(for: .seconds(1))
            for item in items {
                guard !Task.isCancelled else { return }
                guard let uri = item.resURI, let service = StreamingService.detect(in: uri) else { continue }
                await self.prepareDetails(item.songQuery, service: service, key: Self.detailsKey(uri: uri))
            }
            // キューの並びから次の曲が分からないとき（Sonos のシャッフルモードなど）は、知らされた次の曲を調べる
            guard !Task.isCancelled, self.queueNeighbor(of: self.currentTrackNumber, offset: 1) == nil,
                  let next = self.liveNextTrack, let service = next.service, let key = Self.detailsKey(next) else { return }
            await self.prepareDetails(next.songQuery, service: service, key: key)
        }
    }

    private func prepareDetails(_ query: SongQuery, service: StreamingService, key: String) async {
        if let known = preparedDetails[key] {
            if let url = known.artworkURL { _ = await ImageLoader.shared.image(for: url) }
            return
        }
        guard let match = await TrackNameLocalizer.shared.match(query) else { return }
        var details = PreparedDetails(isExplicit: match.explicit == true, songURL: match.songURL)
        if service.adapter.hasRomanizedNames, TrackNameLocalizer.needsLookup(query) {
            details.names = match.names(replacing: query)
        }
        // 読み込めた画像だけを使う（読み込めないと、表示が消えてしまう）
        if let url = match.artworkURL, await ImageLoader.shared.image(for: url) != nil { details.artworkURL = url }
        if preparedDetails.count >= 200 { preparedDetails.removeAll() }
        preparedDetails[key] = details
    }

    /// 前後の曲へ移る操作をしたとき、移る先が分かっていれば、Sonos の曲が替わるのを待たずに画面に出す
    private func showPending(offset: Int) {
        // 裏では、本当に曲が替わったかをロック画面の表示が見ているので、先には出さない
        guard !isInBackground, let host = selectedGroup?.coordinator.host else { return }
        if pendingTrack == nil, queue.indices.contains(currentTrackNumber - 1),
           queue[currentTrackNumber - 1].title != track?.title { return }  // キューの一覧が古い
        let next: PendingTrack
        if let (item, number) = queueNeighbor(of: pendingTrack?.trackNumber ?? currentTrackNumber, offset: offset) {
            let details = item.resURI.flatMap { preparedDetails[Self.detailsKey(uri: $0)] }
            next = PendingTrack(trackNumber: number, title: details?.names?.title ?? item.title,
                                artist: details?.names?.artist ?? item.artist ?? "",
                                artworkURL: details?.artworkURL ?? item.artworkURL(host: host),
                                isExplicit: details?.isExplicit ?? false)
        } else if offset == 1, pendingTrack == nil, let live = liveNextTrack {
            let details = Self.detailsKey(live).flatMap { preparedDetails[$0] }
            next = PendingTrack(title: details?.names?.title ?? live.name, artist: details?.names?.artist ?? live.artist ?? "",
                                artworkURL: details?.artworkURL ?? live.imageURL, isExplicit: details?.isExplicit ?? false)
        } else {
            return
        }
        pendingTrack = next
        pendingTimeout?.cancel()
        pendingTimeout = Task {
            try? await Task.sleep(for: .seconds(Self.pendingLifetime))
            if !Task.isCancelled { self.pendingTrack = nil }
        }
    }

    /// 音楽配信の曲は、Apple のカタログで同じ曲を探して、Explicit（E マーク）かどうかと高解像度のアートワークを得る。
    /// （曲名の日本語化と同じ照合を使うので、問い合わせは1曲につき1回で済む）
    private func loadCatalogDetails(_ track: TrackInfo) {
        guard track.kind == .track, StreamingService.detect(in: track.uri) != nil else { return }
        let identity = track.identity
        let query = track.songQuery
        Task {
            let match = await TrackNameLocalizer.shared.matchRetrying(query) { self.track?.identity == identity }
            guard let match, self.track?.identity == identity else { return }
            self.catalogExplicit = match.explicit == true
            self.catalogSongURL = match.songURL
            guard let url = match.artworkURL else { return }
            // 画像を先に読み込んでから差し替え、読み込み中に表示が消えないようにする
            _ = await ImageLoader.shared.image(for: url)
            guard self.track?.identity == identity else { return }
            self.highResArtworkURL = url
        }
    }

    /// 曲が始まった直後は、すぐと 1・2・3・5・7 秒後に音質を確認する。
    /// 始まりは Lossless（ステレオ）で届き、少し遅れて Dolby Atmos に切り替わることがあるため。
    /// その後は約 3 秒ごとの定期確認（pollSlow）に引き継ぐ
    private func checkQualityAtStart(_ track: TrackInfo, group: SonosGroup) {
        startQualityTask?.cancel()
        let identity = track.identity
        startQualityTask = Task {
            for delay in [0.0, 1, 1, 1, 2, 2] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, self.track?.identity == identity else { return }
                let resolved = await self.resolveQuality(track, group: group)
                guard !Task.isCancelled, self.track?.identity == identity else { return }
                // 分からなかったときは、前に分かった表示を消さない
                if let resolved, resolved != self.quality { self.quality = resolved }
            }
        }
    }

    /// Apple Music の曲名がローマ字なら、カタログで日本語表記を探す
    private func localizeNames(_ track: TrackInfo) {
        guard track.kind == .track, StreamingService.detect(in: track.uri)?.adapter.hasRomanizedNames == true,
              TrackNameLocalizer.needsLookup(track.songQuery) else { return }
        let identity = track.identity
        let query = track.songQuery
        Task {
            let match = await TrackNameLocalizer.shared.matchRetrying(query) { self.track?.identity == identity }
            guard let names = match?.names(replacing: query), self.track?.identity == identity else { return }
            self.trackNames = names
        }
    }

    // MARK: - Topology

    func refreshTopology(preferring preferred: String? = nil) async {
        var hosts: [String] = []
        if let preferred { hosts.append(preferred) }
        if let group = selectedGroup { hosts.append(group.coordinator.host) }
        hosts += groups.flatMap { $0.members.map(\.host) }
        hosts += knownHosts
        let answer = await firstAnswer(from: hosts.uniqued(), stagger: .milliseconds(400)) { host -> (groups: [SonosGroup], batteries: [String: [SpeakerBattery]])? in
            guard let found = try? await SOAPClient(host: host).zoneGroups(), !found.groups.isEmpty else { return nil }
            return found
        }
        if let answer {
            applyTopology(answer.value.groups, batteries: answer.value.batteries)
            return
        }
        if groups.isEmpty { connection = .searching }
    }

    private func applyTopology(_ newGroups: [SonosGroup], batteries newBatteries: [String: [SpeakerBattery]]) {
        let previousCoordinator = selectedGroup?.coordinator.uuid
        if newGroups != groups { groups = newGroups }
        let merged = SpeakerBattery.merge(newBatteries, with: batteryAnswers)
        if merged != batteries { batteries = merged }
        newGroups.flatMap(\.members).forEach { remember($0.host) }

        if let group = selectedGroup, group.coordinator.uuid != selectedCoordinatorID {
            selectedCoordinatorID = group.coordinator.uuid
            UserDefaults.standard.set(group.coordinator.uuid, forKey: Keys.selected)
        }
        connection = .connected

        if selectedGroup?.coordinator.uuid != previousCoordinator {
            resetPlaybackState()
            Task { await self.pollImmediately() }
        }
        if selectedGroup?.coordinator.uuid != live.coordinatorID || selectedGroup?.coordinator.host != live.host {
            connectLive()
        }
        if !didInitialLoad {
            didInitialLoad = true
            Task {
                await self.loadFavorites()
                await self.detectServiceAccounts()
            }
        }
    }

    /// 操作するルーム（グループ）を選ぶ。返す Task は、新しいルームの再生状態を読み終えたら終わる
    @discardableResult
    func select(group: SonosGroup) -> Task<Void, Never>? {
        guard group.coordinator.uuid != selectedGroup?.coordinator.uuid else { return nil }
        selectedCoordinatorID = group.coordinator.uuid
        UserDefaults.standard.set(group.coordinator.uuid, forKey: Keys.selected)
        resetPlaybackState()
        connectLive()
        return Task { await pollImmediately() }
    }

    /// 次に切り替えるルーム（グループ）。切り替え先が無ければ nil
    var nextGroup: SonosGroup? { SonosGroup.next(after: selectedGroup, in: groups) }

    /// 名前の順で次のルーム（グループ）に切り替える。ロック画面のボタンと、再生画面のルーム名の長押し用
    @discardableResult
    func selectNextGroup() -> Task<Void, Never>? {
        nextGroup.flatMap { select(group: $0) }
    }

    private func resetPlaybackState() {
        track = nil
        mediaInfo = nil
        queue = []
        quality = nil
        memberVolumes = [:]
        currentTrackNumber = 0
        positionSeconds = 0
        positionDate = Date()
        phaseRange = nil
        needsVolumeSnapshot = true
        liveItemID = nil
        liveMetadata = nil
        pendingTrack = nil
        queueLane = QueueLane()
        shuffleTarget = nil
        shuffleOriginal = selectedGroup.flatMap { savedShuffleOriginal($0.coordinator.uuid) }
        spotifyConnect = nil
        lyrics.clear()
    }

    func add(_ speaker: SonosSpeaker) {
        guard let group = selectedGroup else { return }
        Task {
            do {
                try await SOAPClient(host: speaker.host).joinGroup(coordinatorUUID: group.coordinator.uuid)
            } catch {
                show(error)
            }
            try? await Task.sleep(for: .milliseconds(700))
            await refreshTopology()
            await refreshMemberVolumes()
        }
    }

    func remove(_ speaker: SonosSpeaker) {
        Task {
            do {
                try await SOAPClient(host: speaker.host).becomeStandalone()
            } catch {
                show(error)
            }
            try? await Task.sleep(for: .milliseconds(700))
            await refreshTopology()
        }
    }

    // MARK: - Transport commands

    /// Sonos に操作を送る。終わるまで待ちたいとき（ロック画面のボタン）は、返る Task を待つ
    @discardableResult
    private func run(_ operation: @escaping @MainActor (SOAPClient) async throws -> Void) -> Task<Void, Never>? {
        guard let client = coordinatorClient else {
            show(SonosError.noGroup)
            return nil
        }
        return Task {
            do {
                try await operation(client)
            } catch {
                SonosFailureLog.record("speaker command", error: error)
                self.stateLockUntil = .distantPast
                self.modeLockUntil = .distantPast
                self.seekLockUntil = .distantPast
                self.pendingTrack = nil
                self.show(error)
            }
            await self.pollImmediately()
        }
    }

    @discardableResult
    func togglePlayPause() -> Task<Void, Never>? {
        let wasPlaying = isPlaying
        positionSeconds = position()
        positionDate = Date()
        transportState = wasPlaying ? .paused : .playing
        stateLockUntil = Date().addingTimeInterval(1.5)
        return run { client in
            if wasPlaying {
                do {
                    try await client.pause()
                } catch SonosError.upnp(let code, _) where code == 701 {
                    try await client.stop() // 一時停止できないライブ配信
                }
            } else {
                try await client.play()
            }
        }
    }

    @discardableResult
    func next() -> Task<Void, Never>? {
        showPending(offset: 1)
        return run { try await $0.next() }
    }

    @discardableResult
    func previous() -> Task<Void, Never>? {
        if duration > 0, position() > 3 {
            return seek(to: 0)
        } else {
            showPending(offset: -1)
            return run { try await $0.previous() }
        }
    }

    /// 必ず前の曲へ（再生位置にかかわらず。ミニプレーヤーのスワイプ用）
    func previousTrack() {
        showPending(offset: -1)
        run { try await $0.previous() }
    }

    @discardableResult
    func seek(to seconds: Double) -> Task<Void, Never>? {
        guard duration > 0 else { return nil }
        // Sonos へは秒単位でしか送れない（秒未満は切り捨てられる）ので、表示もその位置から進める
        let target = max(0, min(seconds, duration - 0.5)).rounded(.down)
        positionSeconds = target
        positionDate = Date()
        // 位置を変えたら Sonos がそこから鳴らし始めるまで少しかかるので、手がかりは「今〜少し前に target」とする
        let now = positionDate.timeIntervalSinceReferenceDate
        phaseRange = (target - now - 0.2)...(target - now + 0.05)
        seekLockUntil = Date().addingTimeInterval(2)
        return run { try await $0.seek(to: target) }
    }

    // MARK: - Shuffle

    /// シャッフル中か。Sonos アプリなどで Sonos のシャッフルモードにされているときもオンと表示する。
    /// Spotify Connect では Sonos のキューを使わないので、Spotify のシャッフルだけを見る
    var isShuffleOn: Bool {
        if spotifyConnect != nil { return playMode.shuffle }
        return shuffleTarget ?? (playMode.shuffle || shuffleOriginal != nil)
    }

    /// Sonomi でシャッフルする前のキューの曲順（曲の URI）。シャッフルを解除するときに元の順へ戻すのに使う
    private(set) var shuffleOriginal: [String]?
    /// 切り替えている途中の、切り替えた後の状態（並べ替えが終わるのを待たずに、ボタンに出す）
    private var shuffleTarget: Bool?
    /// 選んでいるルームのキューの順番待ち
    @ObservationIgnored private var queueLane = QueueLane()

    private static func shuffleStorageKey(_ coordinatorID: String) -> String { "queueShuffleOriginal.\(coordinatorID)" }

    private func savedShuffleOriginal(_ coordinatorID: String) -> [String]? {
        UserDefaults.standard.stringArray(forKey: Self.shuffleStorageKey(coordinatorID))
    }

    /// 操作している間にルームを切り替えても、ほかのルームの記録を書き換えないよう、どのルームのものかを渡す
    private func saveShuffleOriginal(_ value: [String]?, for coordinatorID: String) {
        let key = Self.shuffleStorageKey(coordinatorID)
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        if selectedGroup?.coordinator.uuid == coordinatorID, shuffleOriginal != value { shuffleOriginal = value }
    }

    /// キューを書き換える操作を、前の操作が終わってから行う。
    /// - Parameter stopsReorder: 進んでいる並べ替えがもう要らない操作なら true（終わりを待たずにやめさせる）
    private func runOnQueue(stopsReorder: Bool = false,
                            _ operation: @escaping @MainActor (SOAPClient, QueueLane, Int) async throws -> Void) {
        let lane = queueLane
        let previous = lane.task
        if stopsReorder { lane.generation += 1 }
        let generation = lane.generation
        let task = run { client in
            await previous?.value
            defer { if lane === self.queueLane, lane.generation == generation { self.shuffleTarget = nil } }
            try await operation(client, lane, generation)
        }
        if let task { lane.task = task } else { shuffleTarget = nil }
    }

    /// シャッフルのオン・オフ。
    ///
    /// Apple Music と同じように、オンにすると**キューの曲順そのもの**を並べ替える（いまの曲より後の曲だけ）。
    /// Sonos のシャッフルモードは再生順を Sonos の中で決めるだけで、キューの一覧は元の順のまま返ってくるため、
    /// 次に何が流れるかを表示できない。そこで Sonos のモードはシャッフルなしのまま、キューを並べ替える。
    /// オフにすると、元の順でいまの曲の後に続く曲から並べ直す（`QueueShuffle.unshuffled`）
    func toggleShuffle() {
        let turnsOn = !isShuffleOn
        if spotifyConnect != nil {
            // Spotify Connect では Sonos のキューが使われないので、Spotify のシャッフルを切り替える
            var mode = playMode
            mode.shuffle = turnsOn
            setPlayMode(mode)
            return
        }
        guard let group = selectedGroup else {
            show(SonosError.noGroup)
            return
        }
        let room = group.coordinator.uuid
        shuffleTarget = turnsOn
        runOnQueue(stopsReorder: true) { client, lane, generation in
            // Sonos アプリなどでかけられた Sonos のシャッフルモードを解除する
            try await self.turnOffSonosShuffle(client)
            // 手元の一覧はほかのアプリの操作で古くなっていることがあるので、読み直してから並べ替える
            let items = try await self.fetchQueue(client)
            if lane === self.queueLane { self.apply(queue: items) }
            guard !items.isEmpty else {
                self.saveShuffleOriginal(nil, for: room)
                if turnsOn { self.show(message: "キューに曲がありません") }
                return
            }
            let usesQueue = try await client.mediaInfo().currentURI.hasPrefix("x-rincon-queue:")
            let keep = usesQueue ? min(try await client.positionInfo().trackNumber, items.count) : 0
            let uris = items.map { $0.resURI ?? "" }
            let original = self.savedShuffleOriginal(room)
            if turnsOn {
                // 解除の途中でまたオンにしたときは、途中の順ではなく、残っている元の順を使い続ける
                self.saveShuffleOriginal(original ?? uris, for: room)
                try await self.reorder(items, to: QueueShuffle.shuffled(count: items.count, keeping: keep), group: group,
                                       client: client, lane: lane, generation: generation)
            } else if let original {
                let order = QueueShuffle.unshuffled(uris, original: original, keeping: keep)
                // 途中でやめたとき・失敗したときは記録を残し、もう一度戻せるようにする
                if try await self.reorder(items, to: order, group: group, client: client, lane: lane, generation: generation) {
                    self.saveShuffleOriginal(nil, for: room)
                }
            }
        }
    }

    private func turnOffSonosShuffle(_ client: SOAPClient) async throws {
        guard playMode.shuffle else { return }
        var mode = playMode
        mode.shuffle = false
        modeLockUntil = Date().addingTimeInterval(2)
        try await client.setPlayMode(mode.sonosValue)
        playMode = mode
    }

    /// キューを `order`（`items` の位置の並び）の順に並べ替える。画面には、並べ替えた後の順をすぐ出す。
    /// 最後まで並べ替えたら true、別の操作のために途中でやめたら false
    @discardableResult
    private func reorder(_ items: [DIDLItem], to order: [Int], group: SonosGroup, client: SOAPClient,
                         lane: QueueLane, generation: Int) async throws -> Bool {
        guard lane.generation == generation else { return false }
        let reorder = QueueReorder(order: order)
        lane.reorder = reorder
        lane.revision += 1
        if lane === queueLane {
            queue = order.map { items[$0] }
            prepareNeighbors()
        }
        do {
            let finished = try await reorder.run(isCancelled: { lane.generation != generation }, move: { from, to in
                try await client.reorderQueue(start: from + 1, count: 1, insertBefore: to + 1)
            }, play: { index in
                try await self.playFromQueue(index, group: group, client: client)
            })
            lane.reorder = nil
            if finished, lane === queueLane { await refreshQueue() }
            return finished
        } catch {
            // 途中まで動いているので、画面を本当の順に合わせる
            lane.reorder = nil
            if lane === queueLane { await refreshQueue() }
            throw error
        }
    }

    func cycleRepeat() {
        var mode = playMode
        switch mode.repeatMode {
        case .off: mode.repeatMode = .all
        case .all: mode.repeatMode = .one
        case .one: mode.repeatMode = .off
        }
        setPlayMode(mode)
    }

    private func setPlayMode(_ mode: PlayMode) {
        playMode = mode
        modeLockUntil = Date().addingTimeInterval(2)
        let usesLive = spotifyConnect != nil && live.isConnected
        run { client in
            if usesLive { try await self.live.setPlayMode(mode) } else { try await client.setPlayMode(mode.sonosValue) }
        }
    }

    // MARK: - Volume

    /// 音量操作の開始時に呼ぶ（グループ内の音量バランスを記録し直す）
    func beginVolumeChange() {
        needsVolumeSnapshot = true
        volumeLockUntil = Date().addingTimeInterval(2)
    }

    func setGroupVolume(_ value: Int) {
        let volume = max(0, min(100, value))
        volumeLockUntil = Date().addingTimeInterval(2)
        guard volume != groupVolume else { return }
        groupVolume = volume
        groupVolumeSender.submit(volume)
    }

    func toggleMute() {
        let muted = !groupMuted
        groupMuted = muted
        run { try await $0.setGroupMute(muted) }
    }

    func setMemberVolume(_ speaker: SonosSpeaker, _ value: Int) {
        let volume = max(0, min(100, value))
        memberVolumes[speaker.uuid] = volume
        memberVolumeLocks[speaker.uuid] = Date().addingTimeInterval(2)
        needsVolumeSnapshot = true
        let sender = memberSenders[speaker.uuid] ?? LatestValueSender { value in
            try await SOAPClient(host: speaker.host).setVolume(value)
        }
        memberSenders[speaker.uuid] = sender
        sender.submit(volume)
    }

    /// グループの音量とミュートをスピーカーから読み直す。読めなければ false。
    /// ロック画面のボタンで裏で起動された直後は、まだ音量を読んでおらず 0 のままなので、変える前に呼ぶ
    func refreshGroupVolume() async -> Bool {
        guard let group = selectedGroup else { return false }
        let client = SOAPClient(host: group.coordinator.host)
        async let volumeRequest = try? client.groupVolume()
        async let muteRequest = try? client.groupMute()
        guard let volume = await volumeRequest, group.id == selectedGroup?.id else { return false }
        if volume != groupVolume { groupVolume = volume }
        if let muted = await muteRequest, muted != groupMuted { groupMuted = muted }
        return true
    }

    func refreshMemberVolumes() async {
        guard let group = selectedGroup else { return }
        // 各スピーカーとグループ全体の音量を同時に問い合わせる（1 台ずつ待つと、台数の分だけ遅れる）
        let client = SOAPClient(host: group.coordinator.host)
        async let groupRequest: Int? = Date() >= volumeLockUntil ? try? client.groupVolume() : nil
        let volumes = await withTaskGroup(of: (String, Int?).self) { tasks in
            for member in group.members {
                tasks.addTask { (member.uuid, try? await SOAPClient(host: member.host).volume()) }
            }
            var result: [String: Int] = [:]
            for await (uuid, volume) in tasks { result[uuid] = volume }
            return result
        }
        // 値が変わったときだけ入れる（同じ値でも入れると、スピーカーの画面が 2 秒ごとに描き直される）
        for member in group.members {
            guard let volume = volumes[member.uuid], memberVolumes[member.uuid] != volume else { continue }
            if Date() >= memberVolumeLocks[member.uuid, default: .distantPast] {
                memberVolumes[member.uuid] = volume
            }
        }
        // 問い合わせている間に操作された値は、古い値で戻さない
        if let volume = await groupRequest, Date() >= volumeLockUntil, volume != groupVolume {
            groupVolume = volume
        }
    }

    // MARK: - Queue

    func refreshQueue() async {
        let lane = queueLane
        guard let client = coordinatorClient, lane.reorder == nil else { return }
        let revision = lane.revision
        // 読めなかったときは、途中までの一覧で置き換えない（シャッフル前の曲順の記録まで消えてしまう）
        guard let items = try? await fetchQueue(client),
              lane === queueLane, lane.reorder == nil, lane.revision == revision else { return }
        apply(queue: items)
    }

    private func fetchQueue(_ client: SOAPClient) async throws -> [DIDLItem] {
        var items: [DIDLItem] = []
        while items.count < 1000 {
            let result = try await client.browse("Q:0", start: items.count, count: 100)
            items += result.items
            if result.items.isEmpty || items.count >= result.total { break }
        }
        return items
    }

    /// 読み込んだキューを画面に出し、シャッフル前の曲順の記録を合わせる
    private func apply(queue items: [DIDLItem]) {
        if items != queue {
            queue = items
            prepareNeighbors()
        }
        guard let room = selectedGroup?.coordinator.uuid, let original = shuffleOriginal else { return }
        let reconciled = QueueShuffle.reconciled(original: original, with: items.map { $0.resURI ?? "" })
        if reconciled != original { saveShuffleOriginal(reconciled, for: room) }
    }

    func playQueueItem(at index: Int) {
        guard let group = selectedGroup else { return }
        // 並べ替えの途中では画面と Sonos の順が違うので、並べ替えている側に曲を渡して再生してもらう
        if let reorder = queueLane.reorder, reorder.jump(to: index) { return }
        run { try await self.playFromQueue(index, group: group, client: $0) }
    }

    /// Sonos のキューの `index` 番目（0 から）の曲を再生する
    private func playFromQueue(_ index: Int, group: SonosGroup, client: SOAPClient) async throws {
        if !isPlayingQueue {
            try await client.setAVTransportURI("x-rincon-queue:\(group.coordinator.uuid)#0", metadata: "")
        }
        try await client.seek(trackNumber: index + 1)
        try await client.play()
    }

    func removeQueueItems(at offsets: IndexSet) {
        let positions = offsets.sorted(by: >).map { $0 + 1 }
        queue.remove(atOffsets: offsets)
        runOnQueue { client, _, _ in
            for position in positions { try await client.removeTrackFromQueue(position: position) }
            await self.refreshQueue()
        }
    }

    func moveQueueItem(from source: IndexSet, to destination: Int) {
        guard source.count == 1, let from = source.first else { return }
        queue.move(fromOffsets: source, toOffset: destination)
        runOnQueue { client, _, _ in
            try await client.reorderQueue(start: from + 1, count: 1, insertBefore: destination + 1)
            await self.refreshQueue()
        }
    }

    /// 今のキューをプレイリストとして保存できるか（Spotify Connect ではキューが使われない）
    var canSaveQueue: Bool { !queue.isEmpty && spotifyConnect == nil }

    func saveQueue(title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        runOnQueue { client, _, _ in
            try await client.saveQueue(title: title)
            self.sonosPlaylistsRevision += 1
            self.show(message: "「\(title)」を保存しました")
        }
    }

    func clearQueue() {
        guard let room = selectedGroup?.coordinator.uuid else { return }
        queue = []
        shuffleTarget = nil
        runOnQueue(stopsReorder: true) { client, _, _ in
            try await client.removeAllTracksFromQueue()
            self.saveShuffleOriginal(nil, for: room)
        }
    }

    // MARK: - Playing content

    nonisolated static let streamPrefixes = [
        "x-sonosapi-stream:", "x-sonosapi-radio:", "x-rincon-mp3radio:", "x-sonosapi-hls:",
        "x-sonosapi-hls-static:", "aac:", "hls-radio:", "x-sonos-htastream:", "x-rincon-stream:", "x-rincon:",
    ]

    nonisolated static func isStreamURI(_ uri: String) -> Bool {
        streamPrefixes.contains { uri.hasPrefix($0) }
    }

    /// キューを置き換えて再生（Apple Musicの「再生」と同じ動き）
    func replaceQueueAndPlay(candidates: [(uri: String, metadata: String)], startTrack: Int = 1, shuffle: Bool? = nil,
                             playing content: ServiceContent? = nil) {
        replaceQueueAndPlay(items: [candidates], startTrack: startTrack, shuffle: shuffle, playing: content)
    }

    /// - Parameter items: 順にキューへ入れるもの。それぞれ、候補のうち最初に受け付けられたものを使う
    /// - Parameter content: 再生できたら「最近再生した項目」に記録するもの
    private func replaceQueueAndPlay(items: [[(uri: String, metadata: String)]], startTrack: Int = 1, shuffle: Bool? = nil,
                                     playing content: ServiceContent? = nil) {
        guard let group = selectedGroup else {
            show(SonosError.noGroup)
            return
        }
        let room = group.coordinator.uuid
        let queueURI = "x-rincon-queue:\(room)#0"
        shuffleTarget = shuffle
        runOnQueue(stopsReorder: true) { client, lane, generation in
            try await client.removeAllTracksFromQueue()
            // 新しいキューなので、前のシャッフルの記録は使わない
            self.saveShuffleOriginal(nil, for: room)
            let add = { (uri: String, metadata: String) in
                _ = try await client.addURIToQueue(uri, metadata: metadata, position: 0, asNext: false)
            }
            let prepare = {
                try await client.setAVTransportURI(queueURI, metadata: "")
                // シャッフルは Sonos のモードではなくキューの並べ替えで行う（toggleShuffle を参照）
                if shuffle != nil { try await self.turnOffSonosShuffle(client) }
            }
            if shuffle == true {
                try await Self.fillQueue(items, add: add)
                try await prepare()
                // ランダムに選んだ 1 曲を先頭に動かしてすぐ再生し、残りの曲はそのあとで並べ替える
                var items = try await self.fetchQueue(client)
                let original = items.map { $0.resURI ?? "" }
                let first = items.indices.randomElement() ?? 0
                try await QueueShuffle.start(first: first, move: { from, to in
                    try await client.reorderQueue(start: from + 1, count: 1, insertBefore: to + 1)
                }, seek: { try await client.seek(trackNumber: $0 + 1) }, play: { try await client.play() })
                guard !items.isEmpty else { return }
                self.remember(content)
                items.insert(items.remove(at: first), at: 0)
                self.saveShuffleOriginal(original, for: room)
                try await self.reorder(items, to: QueueShuffle.shuffled(count: items.count, keeping: 1), group: group,
                                       client: client, lane: lane, generation: generation)
                return
            }
            // 何枚もあるときも待たせないよう、1 つ目が入ったら再生を始める
            try await Self.fillQueue(items, add: add) {
                try await prepare()
                if startTrack > 1 { try await client.seek(trackNumber: startTrack) }
                try await client.play()
                self.remember(content)
            }
            await self.refreshQueue()
        }
    }

    /// 順にキューへ入れる。断られたものは飛ばし、1 つも入らなければ最後の理由を投げる。
    /// `onFirst` は、最初の 1 つが入ったところで 1 度だけ呼ぶ
    static func fillQueue(_ items: [[(uri: String, metadata: String)]], add: (_ uri: String, _ metadata: String) async throws -> Void,
                          onFirst: () async throws -> Void = {}) async throws {
        var lastError: Error?
        var started = false
        for candidates in items {
            var added = false
            for candidate in candidates {
                do {
                    try await add(candidate.uri, candidate.metadata)
                    added = true
                    break
                } catch {
                    lastError = error
                }
            }
            if added, !started {
                started = true
                try await onFirst()
            }
        }
        if !started, let lastError { throw lastError }
    }

    func enqueue(candidates: [(uri: String, metadata: String)], mode: EnqueueMode) {
        runOnQueue { client, _, _ in
            let nextPosition = self.isPlayingQueue && self.currentTrackNumber > 0 ? self.currentTrackNumber + 1 : 0
            try await self.addToQueue(candidates, mode: mode) { uri, metadata in
                try await client.addURIToQueue(uri, metadata: metadata,
                                               position: mode == .next ? nextPosition : 0, asNext: mode == .next)
            }
            await self.refreshQueue()
        }
    }

    /// 候補を先頭から順に試し、追加できたら知らせる。どれも断られたら、最後の理由を投げる
    func addToQueue(_ candidates: [(uri: String, metadata: String)], mode: EnqueueMode,
                    add: (_ uri: String, _ metadata: String) async throws -> Void) async throws {
        var lastError: Error?
        for candidate in candidates {
            do {
                try await add(candidate.uri, candidate.metadata)
                queueAdditions += 1
                show(message: mode == .next ? "次に再生に追加しました" : "キューの最後に追加しました")
                return
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
    }

    /// 流し始めたものを「最近再生した項目」に入れる。題名やジャケットを調べるので、再生は待たせない
    private func remember(_ content: ServiceContent?) {
        guard let content else { return }
        Task { await RecentPlays.shared.record(content) }
    }

    private func setTransportAndPlay(uri: String, metadata: String) {
        run { client in
            try await client.setAVTransportURI(uri, metadata: metadata)
            try await client.play()
        }
    }

    /// Sonos のお気に入りを再生する。
    ///
    /// WebSocket につながっていれば、純正 Sonos アプリと同じローカル API で再生する。UPnP では Sonos が
    /// Spotify の追加を拒否するので、Spotify のお気に入りもこちらなら再生できる。
    /// 使えないとき・断られたときは、これまでどおり UPnP で再生する
    func playFavorite(_ favorite: DIDLItem) {
        if live.isConnected, favorite.id.hasPrefix("FV:2/") {
            let favoriteID = String(favorite.id.dropFirst("FV:2/".count))
            let room = selectedGroup?.coordinator.uuid
            let replacesQueue = !(favorite.resURI.map(Self.isStreamURI) ?? false)
            let lane = queueLane
            if replacesQueue { lane.generation += 1 }
            Task {
                do {
                    // 並べ替えが止まるのを待ってから、キューを置き換える
                    if replacesQueue, lane.reorder != nil { await lane.task?.value }
                    try await self.live.loadFavorite(favoriteID)
                    self.remember(RecentPlays.content(of: favorite))
                    // 新しいキューなので、前のシャッフルの記録は使わない
                    if replacesQueue, let room { self.saveShuffleOriginal(nil, for: room) }
                    await self.pollImmediately()
                    await self.refreshQueue()
                } catch {
                    self.playFavoriteWithUPnP(favorite)
                }
            }
            return
        }
        playFavoriteWithUPnP(favorite)
    }

    private func playFavoriteWithUPnP(_ favorite: DIDLItem) {
        guard let uri = favorite.resURI else { return }
        let metadata = favorite.resMD ?? ""
        if Self.isStreamURI(uri) {
            setTransportAndPlay(uri: uri, metadata: metadata)
        } else {
            replaceQueueAndPlay(candidates: [(uri, metadata)], playing: RecentPlays.content(of: favorite))
        }
    }

    /// ライブラリ / プレイリスト内のアイテムを再生。container を渡すと、その位置からコンテナ全体を再生する
    func play(_ item: DIDLItem, in container: DIDLItem? = nil, index: Int = 0, shuffle: Bool? = nil) {
        if item.isFavorite {
            playFavorite(item)
            return
        }
        if let container, let containerURI = container.resURI, !item.isContainer {
            replaceQueueAndPlay(candidates: [(containerURI, DIDL.metadata(for: container))], startTrack: index + 1, shuffle: shuffle,
                                playing: RecentPlays.content(of: container))
            return
        }
        guard let uri = item.resURI else { return }
        if Self.isStreamURI(uri) {
            setTransportAndPlay(uri: uri, metadata: DIDL.metadata(for: item))
        } else {
            replaceQueueAndPlay(candidates: [(uri, DIDL.metadata(for: item))], shuffle: shuffle, playing: RecentPlays.content(of: item))
        }
    }

    func enqueue(_ item: DIDLItem, mode: EnqueueMode) {
        guard let uri = item.resURI else { return }
        if Self.isStreamURI(uri) {
            show(message: "ラジオ局はキューに追加できません")
            return
        }
        enqueue(candidates: [(uri, DIDL.metadata(for: item))], mode: mode)
    }

    /// Apple Music / Spotify の曲・アルバム・プレイリストを、Sonosに登録済みのアカウントで再生する
    func play(_ content: ServiceContent, startIndex: Int = 0, shuffle: Bool? = nil) {
        if let objectID = content.service.adapter.localAPIObjectID(of: content) {
            playThroughLocalAPI(content, objectID: objectID, shuffle: shuffle)
            return
        }
        let candidates = SonosServiceURI.candidates(for: content, account: account(for: content.service))
        replaceQueueAndPlay(candidates: candidates, startTrack: startIndex + 1, shuffle: shuffle, playing: content)
    }

    /// 何枚かの Apple Music のアルバムを続けて再生する（ライブラリのアーティストの「再生」）
    func play(_ contents: [ServiceContent], shuffle: Bool) {
        guard !contents.isEmpty else { return }
        replaceQueueAndPlay(items: contents.map { SonosServiceURI.candidates(for: $0, account: account(for: $0.service)) }, shuffle: shuffle,
                            playing: contents.first)
    }

    /// キューに追加できないサービス（Spotify）を、純正 Sonos アプリと同じローカル API で再生する。
    /// 再生は Spotify Connect で行われ、キューは置き換わる
    private func playThroughLocalAPI(_ content: ServiceContent, objectID: String, shuffle: Bool?) {
        guard let group = selectedGroup else {
            show(SonosError.noGroup)
            return
        }
        let type: String
        switch content.kind {
        case .track: type = "TRACK"
        case .album: type = "ALBUM"
        case .playlist: type = "PLAYLIST"
        }
        let service = content.service
        let serial = account(for: service).serial
        Task {
            do {
                try await SonosLocalAPI.shared.loadContent(host: group.coordinator.host, type: type,
                                                           serviceID: service.sonosServiceID,
                                                           objectID: objectID, accountSerial: serial)
                // 次の曲は Spotify が決めるので、キューの並べ替えではなく Spotify のシャッフルを使う
                if content.kind != .track, let shuffle, shuffle || self.playMode.shuffle {
                    try await SonosLocalAPI.shared.setShuffle(shuffle, host: group.coordinator.host)
                }
            } catch {
                self.show(error)
            }
            await self.pollImmediately()
        }
    }

    func enqueue(_ content: ServiceContent, mode: EnqueueMode) {
        if content.service.adapter.localAPIObjectID(of: content) != nil {
            // Sonos のこの API には「キューに追加」がないため、再生（置き換え）だけに対応する
            show(message: "\(content.service.displayName)は「次に再生」「最後に追加」に対応していません。「再生」を使ってください")
            return
        }
        enqueue(candidates: SonosServiceURI.candidates(for: content, account: account(for: content.service)), mode: mode)
    }

    // MARK: - Browse

    func browse(_ objectID: String, start: Int = 0, count: Int = 200) async throws -> BrowseResult {
        guard let client = coordinatorClient else { throw SonosError.noGroup }
        return try await client.browse(objectID, start: start, count: count)
    }

    func loadFavorites() async {
        guard let result = try? await browse("FV:2", count: 200) else { return }
        // 変わっていなければ入れない（ホームのお気に入りの一覧を描き直さない）
        if result.items != favorites { favorites = result.items }
        learnAccounts(from: result.items.flatMap { [$0.resURI ?? "", $0.resMD ?? ""] })
    }

    /// お気に入りをサービスで絞り込む（nil はすべて）
    func favorites(for service: StreamingService?) -> [DIDLItem] {
        guard let service else { return favorites }
        return favorites.filter { StreamingService.detect($0) == service }
    }

    private func detectServiceAccounts() async {
        guard let client = coordinatorClient else { return }
        if let accounts = try? await client.accounts() {
            for service in StreamingService.allCases {
                if let account = accounts.first(where: { $0.type == service.sonosServiceType }) {
                    linkedServices.insert(service)
                    if detectedSerials[service] == nil { detectedSerials[service] = account.serial }
                }
            }
        }
        if queue.isEmpty { await refreshQueue() }
        learnAccounts(from: favorites.flatMap { [$0.resURI ?? "", $0.resMD ?? ""] } + queue.map { $0.resURI ?? "" })
    }

    /// お気に入りや再生中の URI から、サービスごとのアカウント番号と desc を覚える
    private func learnAccounts(from texts: [String]) {
        for text in texts where !text.isEmpty {
            guard let service = StreamingService.detect(in: text) else { continue }
            // 曲が変わるたびに呼ばれるので、もう入っていれば入れ直さない（入れ直すだけでも画面に変化が通知される）
            if !linkedServices.contains(service) { linkedServices.insert(service) }
            if detectedSerials[service] == nil, let serial = service.serial(in: text) {
                detectedSerials[service] = serial
            }
            if serviceDescs[service] == nil, let desc = service.desc(in: text) {
                serviceDescs[service] = desc
            }
        }
    }

    // MARK: - Settings-ish

    func refreshPlaybackOptions() async {
        guard let client = coordinatorClient else { return }
        async let crossfadeRequest = try? client.crossfadeMode()
        async let sleepTimerRequest = try? client.remainingSleepTimer()
        crossfade = (await crossfadeRequest) ?? false
        sleepTimerRemaining = await sleepTimerRequest
    }

    func setCrossfade(_ on: Bool) {
        crossfade = on
        run { try await $0.setCrossfadeMode(on) }
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimerRemaining = minutes.map { $0 * 60 }
        run { client in
            try await client.configureSleepTimer(seconds: minutes.map { $0 * 60 })
            self.show(message: minutes.map { "\($0)分後に停止します" } ?? "スリープタイマーをオフにしました")
        }
    }

    // MARK: - Quality

    private func resolveQuality(_ track: TrackInfo, group: SonosGroup) async -> AudioQuality? {
        if track.kind == .tv { return await homeTheaterQuality(group) }
        // 純正 Sonos アプリと同じ情報（スピーカーが実際に受け取っている音源の品質）
        if let reported = await SonosLocalAPI.shared.currentTrack(host: group.coordinator.host)?.quality,
           let sonos = AudioQualityDetector.fromSonos(reported) {
            return sonos
        }
        let streamQuality = AudioQualityDetector.fromStream(track)
        if streamQuality?.badge != nil { return streamQuality }
        if let songID = AppleMusicSonos.catalogSongID(in: track.uri) {
            let traits = await AppleMusicService.shared.audioTraits(ofSong: songID)
            let atmos = await supportsAtmos(group.coordinator)
            if let catalog = AudioQualityDetector.fromAppleMusic(traits: traits, speakerSupportsAtmos: atmos) {
                return catalog
            }
        }
        return streamQuality
    }

    private func homeTheaterQuality(_ group: SonosGroup) async -> AudioQuality? {
        guard let info = try? await SOAPClient(host: group.coordinator.host).zoneInfo(),
              let code = Int(info["HTAudioIn"] ?? "") else { return nil }
        return AudioQualityDetector.fromHomeTheater(code: code)
    }

    private func supportsAtmos(_ speaker: SonosSpeaker) async -> Bool {
        if let cached = deviceCache[speaker.uuid] { return cached.supportsAtmos }
        guard let description = try? await SOAPClient(host: speaker.host).deviceDescription() else { return false }
        deviceCache[speaker.uuid] = description
        return description.supportsAtmos
    }

    // MARK: - Live connection (WebSocket)

    /// 選んでいるグループのコーディネーターに WebSocket でつなぐ（つながらなければ問い合わせだけで動く）
    private func connectLive() {
        guard started, pollTask != nil, let group = selectedGroup else { return }
        liveConnectTask?.cancel()
        liveConnectTask = Task {
            await self.live.connect(host: group.coordinator.host, coordinatorID: group.coordinator.uuid)
        }
    }

    private func handleLive(_ event: SonosLiveConnection.Event) {
        switch event {
        case .playback(let status, let receivedAt):
            let itemChanged = status.itemID != liveItemID
            liveItemID = status.itemID
            let previousState = transportState
            if Date() >= stateLockUntil, status.state != transportState { transportState = status.state }
            if let mode = status.playMode { apply(liveMode: mode) }
            // 曲が変わった・再生や一時停止をしたときに届く。その瞬間の位置をミリ秒単位で合わせる
            if Date() >= seekLockUntil, let millis = status.positionMillis {
                reanchor(reported: Double(millis) / 1000, resolution: 0.001, measuredAt: receivedAt,
                         uncertainty: 0.02, restart: true)
            }
            if let id = selectedGroup?.coordinator.uuid, groupPlayback[id]?.state != status.state {
                groupPlayback[id, default: GroupPlayback()].state = status.state
            }
            // 曲の情報（UPnP のメタデータ）はすぐに問い合わせて取り直す
            if itemChanged || previousState != transportState { Task { await self.pollImmediately() } }
        case .metadata(let metadata):
            let currentChanged = metadata.current?.name != liveMetadata?.current?.name
            liveMetadata = metadata
            if let id = selectedGroup?.coordinator.uuid {
                var playback = groupPlayback[id] ?? GroupPlayback()
                playback.title = metadata.current?.name
                playback.artist = metadata.current?.artist
                playback.artworkURL = metadata.current?.imageURL
                playback.localizationQuery = metadata.current?.localizationQuery
                if groupPlayback[id] != playback { groupPlayback[id] = playback }
            }
            if currentChanged { Task { await self.pollImmediately() } }
        case .groupVolume(let volume, let muted):
            if Date() >= volumeLockUntil, volume != groupVolume { groupVolume = volume }
            if muted != groupMuted { groupMuted = muted }
        case .groups(let summaries):
            for summary in summaries where groupPlayback[summary.coordinatorID]?.state != summary.state {
                groupPlayback[summary.coordinatorID, default: GroupPlayback()].state = summary.state
            }
            // グループが組み替わったら、UPnP でスピーカーの一覧（名前・アドレス）を取り直す
            let known = Set(groups.map { Set($0.members.map(\.uuid)) })
            let reported = Set(summaries.map { Set($0.playerIDs) })
            if !groups.isEmpty, known != reported { Task { await self.refreshTopology() } }
        case .favoritesChanged:
            Task { await self.loadFavorites() }
        case .disconnected:
            liveMetadata = nil
            // 少し待ってからつなぎ直す（アプリを閉じている間はつながない）
            Task {
                try? await Task.sleep(for: .seconds(3))
                if !self.live.isConnected { self.connectLive() }
            }
        }
    }

    /// バッテリーの残量を、それぞれのスピーカーに聞き直す（スピーカー選択の画面を開いている間）
    func refreshBatteries() async {
        let answers = await withTaskGroup(of: (String, SpeakerBattery.Reading?).self) { tasks in
            for battery in batteries.values.joined() {
                tasks.addTask { (battery.id, try? await SOAPClient(host: battery.host).battery()) }
            }
            var result: [String: SpeakerBattery.Reading] = [:]
            for await (id, reading) in tasks { result[id] = reading }
            return result
        }
        let now = Date()
        for (id, reading) in answers { batteryAnswers[id] = (reading, now) }
        let merged = SpeakerBattery.merge(batteries, with: batteryAnswers, at: now)
        if merged != batteries { batteries = merged }
    }

    /// すべてのグループの再生状態と再生中の曲を取り直す（スピーカー選択の画面を開いている間）
    func refreshGroupPlayback() async {
        let snapshot = groups
        guard let host = selectedGroup?.coordinator.host else { return }
        async let summariesRequest = SonosLocalAPI.shared.groups(host: host)
        let tracks = await withTaskGroup(of: (String, SonosLocalAPI.CurrentTrack?).self) { tasks in
            for group in snapshot {
                tasks.addTask { (group.coordinator.uuid, await SonosLocalAPI.shared.currentTrack(host: group.coordinator.host)) }
            }
            var result: [String: SonosLocalAPI.CurrentTrack?] = [:]
            for await (uuid, track) in tasks { result[uuid] = track }
            return result
        }
        let summaries = await summariesRequest ?? []
        var result = groupPlayback
        for summary in summaries { result[summary.coordinatorID, default: GroupPlayback()].state = summary.state }
        for group in snapshot {
            let track = tracks[group.coordinator.uuid] ?? nil
            var playback = result[group.coordinator.uuid] ?? GroupPlayback()
            playback.title = track?.name
            playback.artist = track?.artist
            playback.artworkURL = track?.imageURL
            playback.localizationQuery = track?.localizationQuery
            result[group.coordinator.uuid] = playback
        }
        if result != groupPlayback { groupPlayback = result }
    }

    // MARK: - Toast

    func show(_ error: Error) {
        if error is CancellationError { return }
        if let urlError = error as? URLError, urlError.code == .cancelled { return }
        show(message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    func show(message: String, symbol: String? = nil) {
        toast = message
        toastSymbol = symbol
        AccessibilityNotification.Announcement(message).post()
        // 同じ知らせが続いたとき、前の知らせの時間切れで消さない
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self.toast = nil }
        }
    }
}
