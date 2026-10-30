import XCTest
@testable import AMOSMeetingCompanion

final class PlatformIntegrationTests: XCTestCase {
    func testActualServerEnvelopeDoesNotRequireOutboundIdentityFields() throws {
        let json = """
        {"schema_version":1,"event_id":"624c9d18-3797-47cf-9c84-4797ce90f94f",
         "session_id":"s","seq":1,"type":"session.ready","payload":{"follow_up_seconds":8}}
        """
        let event = try JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
        XCTAssertEqual(event.type, "session.ready")
        XCTAssertEqual(event.payload["follow_up_seconds"]?.integer, 8)
    }
    func testServerSnapshotUsesApprovalKey() throws {
        let json = """
        {"capture":"capturing","dialogue":"following","response_id":null,"generation":null,
         "played_through":null,"approval":{"approval_id":"approval-a","scope_version":2,"sentence":"Review this proposal."}}
        """
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.pendingApproval?.scopeVersion, 2)
    }
    func testSocketIsPinnedToHTTPSHostAndExactSessionPath() {
        let id = UUID().uuidString
        let base = URL(string: "https://app.amoslabs.com")!
        let path = "/api/v1/companion/sessions/\(id)/events"
        let url = PlatformClient.socketURL(base: base, path: path, sessionID: id)
        XCTAssertEqual(url?.scheme, "wss")
        XCTAssertEqual(url?.host, "app.amoslabs.com")
        XCTAssertNil(url?.query)
        XCTAssertNil(PlatformClient.socketURL(base: base, path: "https://another.example/steal", sessionID: id))
        XCTAssertNil(PlatformClient.socketURL(base: URL(string: "http://app.amoslabs.com")!, path: path, sessionID: id))
    }
    func testOutOfOrderPCMIsReleasedInOrder() {
        var order = PlaybackOrder()
        XCTAssertTrue(order.begin(id: "response-a", generation: 1))
        let pcm = Data(repeating: 0, count: 4800)
        XCTAssertTrue(order.append(id: "response-a", generation: 1, index: 1, pcm: pcm).isEmpty)
        XCTAssertTrue(order.hasGap)
        let ready = order.append(id: "response-a", generation: 1, index: 0, pcm: pcm)
        XCTAssertEqual(ready.map(\.0), [0, 1])
        XCTAssertFalse(order.hasGap)
    }
    func testInterruptedAndOldGenerationsCannotReplay() {
        var order = PlaybackOrder()
        let pcm = Data(repeating: 1, count: 4800)
        _ = order.begin(id: "old", generation: 1)
        order.stop()
        XCTAssertTrue(order.append(id: "old", generation: 1, index: 0, pcm: pcm).isEmpty)
        XCTAssertFalse(order.begin(id: "old", generation: 1))
        XCTAssertTrue(order.begin(id: "new", generation: 2))
        XCTAssertTrue(order.append(id: "old", generation: 1, index: 0, pcm: pcm).isEmpty)
        XCTAssertEqual(order.append(id: "new", generation: 2, index: 0, pcm: pcm).count, 1)
    }
    func testPCMRejectsMalformedAndOverCapChunks() {
        var order = PlaybackOrder()
        _ = order.begin(id: "a", generation: 1)
        XCTAssertTrue(order.append(id: "a", generation: 1, index: 0, pcm: Data([0])).isEmpty)
        XCTAssertTrue(order.append(id: "a", generation: 1, index: 250, pcm: Data(repeating: 0, count: 4800)).isEmpty)
        XCTAssertEqual(order.nextIndex, 0)
    }
    func testTextOutboxSurvivesEncodingWithoutLosingSequence() throws {
        var ledger = EventLedger()
        _ = ledger.make(type: "transcript.final", payload: ["text": .string("A test span")], session: "s", tenant: "t", actor: "u")
        let data = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(EventLedger.self, from: data)
        XCTAssertEqual(restored.nextSequence, 2)
        XCTAssertEqual(restored.pending.count, 1)
    }
    func testLoginUsesExistingPlatformMembershipShape() throws {
        let value: [String: Any] = ["user_id": "u", "tenant_id": "t", "tenant_slug": "company", "role": "member",
            "tenants": [["user_id": "u", "tenant_id": "t", "tenant_slug": "company", "tenant_name": "The Company",
                          "role": "member", "is_active": true]],
            "access_token": "test-access", "refresh_token": "test-refresh", "expires_in": 3600]
        let response = try JSONDecoder().decode(LoginResponse.self, from: JSONSerialization.data(withJSONObject: value))
        XCTAssertEqual(response.tenants.first?.tenantName, "The Company")
        XCTAssertEqual(response.expiresIn, 3600)
    }
}
