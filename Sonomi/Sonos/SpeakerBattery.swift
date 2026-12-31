import Foundation

/// 持ち運べるスピーカー（Roam・Move）のバッテリー
struct SpeakerBattery: Identifiable, Equatable, Sendable {
    /// ステレオペアのどちら側か
    enum Side: Sendable {
        case left, right
        var label: String { self == .left ? "L" : "R" }
        /// 読み上げ用
        var spoken: String { self == .left ? "左" : "右" }
    }

    /// 残量と、電源につながっているか
    struct Reading: Equatable, Sendable {
        var level: Int
        var isCharging: Bool
    }

    /// スピーカーの ID。ペアでは、一覧に出ないほうのスピーカーのこともある
    let id: String
    let host: String
    var side: Side?
    var level: Int
    var isCharging: Bool

    var isLow: Bool { level <= 20 && !isCharging }

    var symbol: String {
        isCharging ? "battery.100percent.bolt" : "battery.\((level + 12) / 25 * 25)percent"
    }

    var spoken: String {
        "\(side.map { $0.spoken + "の" } ?? "")バッテリー \(level)%" + (isCharging ? "、充電中" : "")
    }

    /// スピーカーの一覧に入っている残量は、数分遅れていることがある。本体に聞いた答えが新しいうちは、そちらを使う
    static func merge(_ list: [String: [SpeakerBattery]], with answers: [String: (reading: Reading, date: Date)],
                      at now: Date = Date()) -> [String: [SpeakerBattery]] {
        list.mapValues { batteries in
            batteries.map { battery in
                guard let answer = answers[battery.id], now.timeIntervalSince(answer.date) < 60 else { return battery }
                var battery = battery
                battery.level = answer.reading.level
                battery.isCharging = answer.reading.isCharging
                return battery
            }
        }
    }
}

extension SpeakerBattery.Reading {
    /// 本体の /status/batterystatus の返事。バッテリーの無いスピーカーは、中身が空の返事をする
    init?(xml: Data) {
        guard let nodes = XMLTreeParser.parse(data: xml)?.descendants(named: "Data") else { return nil }
        func value(_ name: String) -> String? { nodes.first { $0.attributes["name"] == name }?.trimmedText }
        guard let level = value("Level").flatMap({ Int($0) }), 0...100 ~= level else { return nil }
        // 電源につながっている間は、充電台（SONOS_CHARGING_RING）や USB（USB_POWER）になる
        self.init(level: level, isCharging: value("PowerSource").map { !$0.isEmpty && $0 != "BATTERY" } ?? false)
    }

    /// スピーカーの一覧の MoreInfo（"RawBattPct:29,BattPct:27,BattChg:NOT_CHARGING,BattTmp:28"）
    init?(moreInfo: String) {
        var values: [String: String] = [:]
        for pair in moreInfo.split(separator: ",") {
            let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        guard let level = Int(values["BattPct"] ?? ""), 0...100 ~= level else { return nil }
        self.init(level: level, isCharging: values["BattChg"] == "CHARGING")
    }
}

extension Topology {
    /// ルーム（一覧に出るスピーカー）の ID ごとの、バッテリーの残量。バッテリーの無いルームは入れない。
    /// ステレオペアは、一覧に出ないほうのスピーカーもまとめて、左から並べる
    static func batteries(_ xml: String) -> [String: [SpeakerBattery]] {
        guard let root = XMLTreeParser.parse(string: xml) else { return [:] }
        let members = root.descendants(named: "ZoneGroupMember")
        let visible = Set(members.filter { $0.attributes["Invisible"] != "1" }.compactMap { $0.attributes["UUID"] })
        var rooms: [String: [SpeakerBattery]] = [:]
        for member in members {
            guard let uuid = member.attributes["UUID"],
                  let host = URL(string: member.attributes["Location"] ?? "")?.host,
                  let reading = SpeakerBattery.Reading(moreInfo: member.attributes["MoreInfo"] ?? "") else { continue }
            // "ID:LF,LF;ID:RF,RF"
            let channels = (member.attributes["ChannelMapSet"] ?? "").split(separator: ";").map {
                $0.split(separator: ":", maxSplits: 1).map(String.init)
            }.filter { $0.count == 2 }
            guard let room = visible.contains(uuid) ? uuid : channels.map({ $0[0] }).first(where: visible.contains) else { continue }
            let side: SpeakerBattery.Side? = switch channels.first(where: { $0[0] == uuid })?[1] {
            case "LF,LF": .left
            case "RF,RF": .right
            default: nil
            }
            rooms[room, default: []].append(SpeakerBattery(id: uuid, host: host, side: side,
                                                           level: reading.level, isCharging: reading.isCharging))
        }
        return rooms.mapValues { $0.sorted { $0.side == .left && $1.side != .left } }
    }
}

extension SOAPClient {
    /// 本体に聞いたバッテリーの残量
    func battery() async throws -> SpeakerBattery.Reading? {
        SpeakerBattery.Reading(xml: try await get("/status/batterystatus"))
    }
}
