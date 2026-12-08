import XCTest
@testable import AMOSMeetingCompanion

@MainActor
private final class ScriptedSocket: CompanionSocket {
    let statusCode: Int?
    var sent: [String] = []
    private var messages: [Data]
    private var pending: CheckedContinuation<Data, Error>?
    private var closed = false
    init(status: Int = 101, messages: [Data] = []) { self.statusCode = status; self.messages = messages }
    func open() async throws {
        if statusCode != 101 { throw APIError(status: statusCode ?? 0, code: "socket_upgrade") }
    }
    func send(_ text: String) async throws { sent.append(text) }
    func receive() async throws -> Data {
        if closed { throw CancellationError() }
        if !messages.isEmpty { return messages.removeFirst() }
        return try await withCheckedThrowingContinuation { pending = $0 }
    }
    func close() {
        closed = true
        let waiting = pending; pending = nil; waiting?.resume(throwing: CancellationError())
    }
}

final class CompanionConnectionTests: XCTestCase {
    @MainActor func testQueuedMeetingRequestsKeepTheirOriginalVoice() async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let created = PlatformClient.SessionResponse(sessionID: id, expiresIn: 3600, followUpSeconds: 8,
            terms: [], websocketPath: "/api/v1/companion/sessions/\(id)/events")
        let connection = try CompanionConnection(api: PlatformClient(baseURL: URL(string: "https://app.amoslabs.com")!),
            identity: identity(), created: created, tokenProvider: { _ in "test-token" }, outboxDirectory: directory)
        var voice = CompanionVoice.british
        connection.voice = { voice }
        connection.record("turn.commit", ["text": .string("First question")])
        voice = .american
        connection.record("turn.commit", ["text": .string("Second question")])
        for selected in [CompanionVoice.amos, .ames, .ryan] {
            voice = selected
            connection.record("turn.commit", ["text": .string("Next question")])
        }
        let data = try Data(contentsOf: directory.appending(path: "\(id).json"))
        let ledger = try JSONDecoder().decode(EventLedger.self, from: data)
        XCTAssertEqual(ledger.pending.map { $0.payload["voice"] }, [.string("bm_george"), .string("af_bella"), .string("Amos"), .string("Ames"), .string("Ryan")])
        await connection.close(reason: "user")
    }
    private func identity() throws -> LoginResponse {
        let value: [String: Any] = ["user_id": "test-user", "tenant_id": "test-company", "tenant_slug": "test",
            "role": "member", "tenants": [], "access_token": "test", "refresh_token": "test", "expires_in": 3600]
        return try JSONDecoder().decode(LoginResponse.self, from: JSONSerialization.data(withJSONObject: value))
    }
    private func ready(sessionID: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schema_version": 1, "event_id": UUID().uuidString,
            "session_id": sessionID, "seq": 1, "type": "session.ready", "payload": ["follow_up_seconds": 8]])
    }

    @MainActor func testStartRetriesOtherWorkersWithoutCreatingAnotherSession() async throws {
        let id = UUID().uuidString
        let created = PlatformClient.SessionResponse(sessionID: id, expiresIn: 3600, followUpSeconds: 8,
            terms: [], websocketPath: "/api/v1/companion/sessions/\(id)/events")
        let wrongWorker1 = ScriptedSocket(status: 404)
        let wrongWorker2 = ScriptedSocket(status: 404)
        let owner = ScriptedSocket(messages: [try ready(sessionID: id)])
        var sockets = [wrongWorker1, wrongWorker2, owner]
        var attempts = 0
        var failed = false
        let established = expectation(description: "Original meeting reached its owning worker")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try CompanionConnection(api: PlatformClient(baseURL: URL(string: "https://app.amoslabs.com")!),
            identity: identity(), created: created, tokenProvider: { _ in "test-token" },
            socketFactory: { session, _ in
                XCTAssertEqual(session.sessionID, id)
                attempts += 1
                return sockets.removeFirst()
            }, outboxDirectory: directory, retrySleep: { _ in })
        connection.onEvent = { if $0.type == "session.ready" { established.fulfill() } }
        connection.onFatal = { _ in failed = true }
        connection.open(startPayload: [:])
        await fulfillment(of: [established], timeout: 5)
        await connection.close(reason: "user")
        XCTAssertEqual(attempts, 3)
        XCTAssertFalse(failed)
        XCTAssertTrue(wrongWorker1.sent.isEmpty)
        let starts = try owner.sent.map { try JSONDecoder().decode(CompanionEvent.self, from: Data($0.utf8)) }
            .filter { $0.type == "session.start" }
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(starts.first?.sessionID, id)
        XCTAssertEqual(starts.first?.seq, 1)
    }

    @MainActor func testGenuinelyMissingSessionStopsAfterBoundedRetries() async throws {
        let id = UUID().uuidString
        let created = PlatformClient.SessionResponse(sessionID: id, expiresIn: 3600, followUpSeconds: 8,
            terms: [], websocketPath: "/api/v1/companion/sessions/\(id)/events")
        var attempts = 0
        var code: String?
        let failed = expectation(description: "Missing session is not retried forever")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try CompanionConnection(api: PlatformClient(baseURL: URL(string: "https://app.amoslabs.com")!),
            identity: identity(), created: created, tokenProvider: { _ in "test-token" },
            socketFactory: { _, _ in attempts += 1; return ScriptedSocket(status: 404) },
            outboxDirectory: directory, retrySleep: { _ in })
        connection.onFatal = { error in code = (error as? APIError)?.code; failed.fulfill() }
        connection.open(startPayload: [:])
        await fulfillment(of: [failed], timeout: 5)
        await connection.close(reason: "user")
        XCTAssertEqual(attempts, 12)
        XCTAssertEqual(code, "session_unavailable")
    }

    @MainActor func testUnauthorizedSocketRefreshesOnlyOnce() async throws {
        let id = UUID().uuidString
        let created = PlatformClient.SessionResponse(sessionID: id, expiresIn: 3600, followUpSeconds: 8,
            terms: [], websocketPath: "/api/v1/companion/sessions/\(id)/events")
        var attempts = 0
        var code: String?
        let failed = expectation(description: "Authorization failure ends without a refresh loop")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try CompanionConnection(api: PlatformClient(baseURL: URL(string: "https://app.amoslabs.com")!),
            identity: identity(), created: created, tokenProvider: { _ in "test-token" },
            socketFactory: { _, _ in attempts += 1; return ScriptedSocket(status: 401) },
            outboxDirectory: directory, retrySleep: { _ in })
        connection.onFatal = { error in code = (error as? APIError)?.code; failed.fulfill() }
        connection.open(startPayload: [:])
        await fulfillment(of: [failed], timeout: 5)
        await connection.close(reason: "user")
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(code, "session_unauthorized")
    }
}
