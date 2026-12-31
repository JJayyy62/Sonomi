import Foundation
import Testing
@testable import Sonomi

/// 持ち運べるスピーカーのバッテリー残量を、スピーカーの一覧と本体の返事から読むこと
struct SpeakerBatteryTests {
    private static let pair = "R:RF,RF;L:LF,LF"

    private func member(_ uuid: String, _ host: Int, more: String, map: String? = nil, hidden: Bool = false) -> String {
        "<ZoneGroupMember UUID=\"\(uuid)\" Location=\"http://192.0.2.\(host):1400/xml/device_description.xml\" ZoneName=\"Room\""
            + (map.map { " ChannelMapSet=\"\($0)\"" } ?? "") + (hidden ? " Invisible=\"1\"" : "") + " MoreInfo=\"\(more)\"/>"
    }

    private func batteries(_ members: String..., coordinator: String = "R") -> [String: [SpeakerBattery]] {
        Topology.batteries("<ZoneGroupState><ZoneGroups><ZoneGroup Coordinator=\"\(coordinator)\" ID=\"g\">\(members.joined())"
            + "</ZoneGroup></ZoneGroups></ZoneGroupState>")
    }

    private func battery(_ level: Int, id: String = "R", charging: Bool = false, side: SpeakerBattery.Side? = nil) -> SpeakerBattery {
        SpeakerBattery(id: id, host: "192.0.2.1", side: side, level: level, isCharging: charging)
    }

    // MARK: 一覧から

    @Test func readsTheLevelFromTheSpeakerList() {
        let found = batteries(member("R", 1, more: "RawBattPct:29,BattPct:27,BattChg:NOT_CHARGING,BattTmp:28"))
        #expect(found == ["R": [battery(27)]])
    }

    @Test func readsCharging() {
        #expect(batteries(member("R", 1, more: "BattPct:80,BattChg:CHARGING"))["R"]?.first?.isCharging == true)
    }

    @Test func speakersWithoutABatteryHaveNone() {
        #expect(batteries(member("R", 1, more: "TargetRoomName:Sonos Beam")).isEmpty)
        #expect(batteries(member("R", 1, more: "BattPct:255,BattChg:NOT_CHARGING")).isEmpty)
        #expect(batteries(member("R", 1, more: "")).isEmpty)
    }

    /// ステレオペアの片方は一覧に出ないスピーカーなので、出るほうのルームにまとめ、左から並べる
    @Test func aStereoPairShowsBothSides() {
        let found = batteries(member("R", 1, more: "BattPct:27,BattChg:NOT_CHARGING", map: Self.pair),
                              member("L", 2, more: "BattPct:60,BattChg:NOT_CHARGING", map: Self.pair, hidden: true))
        #expect(found.keys.sorted() == ["R"])
        #expect(found["R"]?.map(\.id) == ["L", "R"])
        #expect(found["R"]?.map(\.side) == [.left, .right])
        #expect(found["R"]?.map(\.level) == [60, 27])
        #expect(found["R"]?.first?.host == "192.0.2.2")
    }

    /// 同じグループで再生しているだけの別のルームは、まとめない
    @Test func groupedRoomsStaySeparate() {
        let found = batteries(member("R", 1, more: "BattPct:27"), member("M", 3, more: "BattPct:90"))
        #expect(found["R"]?.map(\.level) == [27])
        #expect(found["M"]?.map(\.level) == [90])
    }

    // MARK: 本体から

    private func status(_ level: String, _ source: String) -> SpeakerBattery.Reading? {
        SpeakerBattery.Reading(xml: Data("""
            <?xml version="1.0" ?><ZPSupportInfo><LocalBatteryStatus><Data name="Health">GREEN</Data>
            <Data name="Level">\(level)</Data><Data name="PowerSource">\(source)</Data></LocalBatteryStatus></ZPSupportInfo>
            """.utf8))
    }

    @Test func readsTheSpeakersOwnAnswer() {
        #expect(status("58", "BATTERY") == .init(level: 58, isCharging: false))
        #expect(status("58", "SONOS_CHARGING_RING") == .init(level: 58, isCharging: true))
        #expect(status("58", "USB_POWER") == .init(level: 58, isCharging: true))
        #expect(status("", "BATTERY") == nil)
        #expect(SpeakerBattery.Reading(xml: Data("<ZPSupportInfo></ZPSupportInfo>".utf8)) == nil)
    }

    /// 本体に聞いたばかりの値を、遅れて届く一覧の値で戻さない。古くなったら一覧の値を使う
    @Test func aFreshAnswerWinsOverTheList() {
        let now = Date()
        let answer = SpeakerBattery.Reading(level: 27, isCharging: true)
        let list = ["R": [battery(30)]]
        #expect(SpeakerBattery.merge(list, with: ["R": (answer, now.addingTimeInterval(-20))], at: now) == ["R": [battery(27, charging: true)]])
        #expect(SpeakerBattery.merge(list, with: ["R": (answer, now.addingTimeInterval(-90))], at: now) == list)
        #expect(SpeakerBattery.merge(list, with: [:], at: now) == list)
    }

    // MARK: 表示

    @Test func symbolsFollowTheLevel() {
        #expect([0, 12, 13, 37, 50, 88, 100].map { battery($0).symbol } == [
            "battery.0percent", "battery.0percent", "battery.25percent", "battery.25percent",
            "battery.50percent", "battery.100percent", "battery.100percent"])
        #expect(battery(30, charging: true).symbol == "battery.100percent.bolt")
    }

    @Test func warnsOnlyWhenLowAndNotCharging() {
        #expect(battery(20).isLow)
        #expect(!battery(21).isLow)
        #expect(!battery(5, charging: true).isLow)
    }

    /// 画面では L / R、読み上げでは左・右
    @Test func sidesAreShownAsLetters() {
        #expect(SpeakerBattery.Side.left.label == "L")
        #expect(SpeakerBattery.Side.right.label == "R")
    }

    @Test func isReadAloudWithItsSide() {
        #expect(battery(27).spoken == "バッテリー 27%")
        #expect(battery(27, side: .right).spoken == "右のバッテリー 27%")
        #expect(battery(60, charging: true, side: .left).spoken == "左のバッテリー 60%、充電中")
    }
}
