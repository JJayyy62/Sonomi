import Foundation
import Network
import Testing
@testable import Sonomi

/// スピーカーに断られた理由（エラー番号・かかった時間）が残り、曲の ID やアカウント番号は残らないこと
struct SonosFailureLogTests {
    @Test func keepsTheErrorCodeAndTime() {
        let text = SonosFailureLog.describe("add to queue", error: SonosError.upnp(code: 800, action: "AddURIToQueue"),
                                            elapsed: .milliseconds(3541))
        #expect(text == "add to queue failed after 3541 ms: UPnP error 800 (AddURIToQueue)")
    }

    @Test func leavesOutAddresses() {
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "http://192.168.0.2:1400/secret")!])
        #expect(SonosFailureLog.describe("add", error: error, elapsed: nil) == "add failed: NSURLErrorDomain -1001")
    }

    /// 偽のスピーカーが断ったとき、エラー番号がそのまま呼び出し側へ届く（ログは同じ失敗から書かれる）
    @Test func reportsTheSpeakersRefusal() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body><s:Fault><detail>"
                    + "<UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>800</errorCode></UPnPError>"
                    + "</detail></s:Fault></s:Body></s:Envelope>"
                let head = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        do {
            try await SOAPClient(host: "127.0.0.1", port: Int(port))
                .addURIToQueue("x-test:private-id?sn=3", metadata: "", position: 0, asNext: false)
            Issue.record("断られるはず")
        } catch SonosError.upnp(let code, let action) {
            #expect(code == 800)
            #expect(action == "AddURIToQueue")
        }
    }
}
