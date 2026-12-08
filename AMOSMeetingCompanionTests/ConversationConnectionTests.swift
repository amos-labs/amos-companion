import XCTest
@testable import AMOSMeetingCompanion

@MainActor private final class ConversationTestSocket: CompanionSocket {
    var statusCode: Int? = 101
    var sent: [[String: JSONValue]] = []
    var reader: CheckedContinuation<Data, Error>?
    func open() async throws {}
    func send(_ text: String) async throws { sent.append(try JSONDecoder().decode([String:JSONValue].self, from: Data(text.utf8))) }
    func receive() async throws -> Data { try await withCheckedThrowingContinuation { reader = $0 } }
    func close() { let waiting = reader; reader = nil; waiting?.resume(throwing: APIError(status: 0, code: "closed")) }
}
final class ConversationConnectionTests: XCTestCase {
    @MainActor func testNewVoicesReachEveryLiveRequest() async throws {
        let socket = ConversationTestSocket()
        let ready = expectation(description: "Connected")
        let client = ConversationConnection(token: { _ in "fixture" }, factory: { _ in socket })
        var voice = CompanionVoice.amos
        client.voice = { voice }
        client.onConnection = { if $0 { ready.fulfill() } }
        defer { client.close() }
        client.open()
        await fulfillment(of: [ready], timeout: 2)
        guard case .object(let resume) = socket.sent.first?["payload"] else { return XCTFail("Missing resume") }
        XCTAssertEqual(resume["voice"], .string("Amos"))
        for (selected, wireID) in [(CompanionVoice.ames, "Ames"), (.ryan, "Ryan"), (.amos, "Amos")] {
            voice = selected
            for type in ["voice.set", "message.send", "turn.commit"] {
                try await client.send(type, ["text": .string("Fixture request")])
                guard case .object(let payload) = socket.sent.last?["payload"] else { return XCTFail("Missing payload") }
                XCTAssertEqual(payload["voice"], .string(wireID))
            }
        }
    }

    @MainActor func testReconnectSendsCursorButNeverReplaysMessage() async throws {
        let first = ConversationTestSocket(), second = ConversationTestSocket()
        var opens = 0
        let connected = expectation(description: "first connection")
        let reconnected = expectation(description: "second connection")
        let client = ConversationConnection(token: { _ in "disposable-token" }, factory: { _ in opens += 1; return opens == 1 ? first : second })
        var cursor = 0
        client.cursor = { cursor }
        var voice = CompanionVoice.british
        client.voice = { voice }
        client.onConnection = { online in if online { if opens == 1 { connected.fulfill() } else { reconnected.fulfill() } } }
        defer { client.close() }
        client.open()
        await fulfillment(of: [connected], timeout: 2)
        try await client.send("message.send", ["text":.string("Only once")])
        guard case .object(let message) = first.sent.last?["payload"] else { return XCTFail("Missing message") }
        XCTAssertEqual(message["voice"], .string("bm_george"))
        voice = .american
        cursor = 17; client.reconnect()
        await fulfillment(of: [reconnected], timeout: 3)
        XCTAssertEqual(first.sent.filter { $0["type"] == .string("message.send") }.count, 1)
        XCTAssertFalse(second.sent.contains { $0["type"] == .string("message.send") })
        guard case .object(let payload) = second.sent.first?["payload"] else { return XCTFail("Missing resume payload") }
        XCTAssertEqual(payload["last_server_seq"], .number(17))
        XCTAssertEqual(payload["speak"], .bool(true))
        XCTAssertEqual(payload["voice"], .string("af_bella"))
    }
}
