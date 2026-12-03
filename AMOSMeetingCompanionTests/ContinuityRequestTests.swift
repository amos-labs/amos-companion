import XCTest
@testable import AMOSMeetingCompanion

final class ContinuityRequestTests: XCTestCase {
    func testIndividualWorkerReadRejectsASubstitutedCard() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let api = f.client { _ in .init(data:f.decisionData(f.decision())) }
        do {
            _ = try await api.workerDecision(UUID(),account:f.account,token:"fixture")
            XCTFail("A different card must not supply the status of an uncertain submission")
        } catch let error as APIError { XCTAssertEqual(error.code,"invalid_worker_result") }
    }
    func testLinkedCreateSocketSpeechAndFilesCarryPinnedHeadersAndExactInt64Cursor() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let session = UUID().uuidString, response = UUID().uuidString, file = UUID().uuidString
        let api = f.client { request in
            if request.url!.path == "/api/v1/companion/sessions" {
                return .init(data:f.json(["session_id":session,"mode":"conversation","websocket_path":"/api/v1/companion/sessions/\(session)/events","voice":true]))
            }
            if request.httpMethod == "POST" { return .init(data:f.json(["file_id":file,"name":"fixture.txt","kind":"text"])) }
            return .init(data:Data("fixture".utf8))
        }
        let largeCursor: Int64 = 9_007_199_254_740_993
        let link = ContinuityLink(scope:f.scope,device:f.device,clearAfter:largeCursor,model:.frontier)
        let created = try await api.conversationSession(token:"fixture",link:link)
        let socket = try api.conversationSocket(created,token:"fixture",account:f.account)
        let upgrade = try XCTUnwrap(socket.originalRequest)
        XCTAssertEqual(upgrade.value(forHTTPHeaderField:"X-AMOS-Tenant"),f.tenant.uuidString.lowercased())
        XCTAssertEqual(upgrade.value(forHTTPHeaderField:"X-AMOS-User"),f.user.uuidString.lowercased())
        _ = try await api.conversationSpeech(sessionID:session,responseID:response,part:0,voice:.british,token:"fixture",account:f.account)
        _ = try await api.attachConversationFile(sessionID:session,name:"fixture.txt",data:Data("fixture".utf8),token:"fixture",account:f.account)
        _ = try await api.protectedData(path:"/api/v1/companion/sessions/\(session)/files/\(file)",token:"fixture",account:f.account)
        let requests = ContinuityHTTPRegistry.shared.requests(f.host)
        XCTAssertEqual(requests.count,4)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"Bearer fixture")
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-AMOS-Tenant"),f.tenant.uuidString.lowercased())
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-AMOS-User"),f.user.uuidString.lowercased())
            XCTAssertNil(request.value(forHTTPHeaderField:"X-AMOS-Worker-Key"))
        }
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with:XCTUnwrap(requests.first?.httpBody)) as? [String:Any])
        XCTAssertEqual((body["clear_after"] as? NSNumber)?.int64Value,largeCursor)
        XCTAssertEqual(body["model"] as? String,"frontier")
        XCTAssertEqual(body["continuity_id"] as? String,f.company.uuidString.lowercased())
    }
    func testScopeOriginMismatchAndInvalidAccountNeverTransmitTheBearer() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let api = f.client()
        let wrong = ContinuityScope(origin:"https://wrong.test.invalid",tenant:f.tenant,user:f.user,conversation:f.company)
        do { _ = try await api.conversationSession(token:"private-fixture",link:.init(scope:wrong,device:f.device,clearAfter:0,model:.included)); XCTFail("Wrong origin accepted") }
        catch { XCTAssertEqual((error as? APIError)?.code,"scope_origin_mismatch") }
        do { _ = try await api.continuityIdentity(account:.init(tenant:"invalid",user:f.user.uuidString),token:"private-fixture"); XCTFail("Invalid account accepted") }
        catch { XCTAssertEqual((error as? APIError)?.code,"invalid_account") }
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
    }
    func testOAuthDiscoveryRetainsHostedPermissionsAlongsideContinuity() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let api = f.client { _ in .init(data:f.json(["scopes_supported":["intelligence:use","coding_jobs:read","continuity:sync","data:read"]])) }
        let scopes = try await api.oauthConsentScopes().split(separator:" ").map(String.init)
        XCTAssertEqual(Set(scopes),["intelligence:use","coding_jobs:read","continuity:sync","data:read"])
        XCTAssertNil(ContinuityHTTPRegistry.shared.requests(f.host).first?.value(forHTTPHeaderField:"Authorization"))
    }
    func testIdentityRejectsArbitraryConversationEvenForTheRightMembership() throws {
        let f = ContinuityFixture()
        let invalid = f.json(["tenant_id":f.tenant.uuidString,"user_id":f.user.uuidString,"company_conversation_id":UUID().uuidString,"personal_conversation_id":f.personal.uuidString])
        let identity = try JSONDecoder().decode(ContinuityIdentity.self,from:invalid)
        XCTAssertThrowsError(try identity.validate(f.account))
    }
}
