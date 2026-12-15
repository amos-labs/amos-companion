import XCTest
@testable import AMOSMeetingCompanion

private final class StubRegistry: @unchecked Sendable {
    static let shared = StubRegistry()
    private let lock = NSLock()
    private var stubs: [String: (Int, Data)] = [:]
    private var requests: [String: URLRequest] = [:]
    private var paths: [String: [String: (Int, Data)]] = [:]
    func set(host: String, status: Int, data: Data) {
        lock.lock(); defer { lock.unlock() }; stubs[host] = (status, data)
    }
    func set(host: String, path: String, status: Int, data: Data) {
        lock.lock(); defer { lock.unlock() }; paths[host, default: [:]][path] = (status, data)
    }
    func receive(_ request: URLRequest) -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }
        let host = request.url!.host!
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var body = Data(); var bytes = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                body.append(contentsOf: bytes.prefix(count))
            }
            recorded.httpBody = body
        }
        requests[host] = recorded
        return paths[host]?[request.url!.path] ?? stubs[host] ?? (500, Data())
    }
    func request(host: String) -> URLRequest? {
        lock.lock(); defer { lock.unlock() }; return requests[host]
    }
}
private final class ContractURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".test.invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = StubRegistry.shared.receive(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

final class PlatformRequestTests: XCTestCase {
    private func client(_ host: String) -> PlatformClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ContractURLProtocol.self]
        return PlatformClient(baseURL: URL(string: "https://\(host)")!, transport: URLSession(configuration: config))
    }
    func testWorkerInboxUsesPinnedAccountAndFiltersPersonalDecisions() async throws {
        let host = "worker-inbox.test.invalid"
        let company = UUID(), personal = UUID(), id = UUID()
        let account = WorkerAccount(tenant: UUID().uuidString, user: UUID().uuidString)
        func row(_ conversation: UUID) -> [String: Any] {
            ["status": "pending", "spec": ["action_id": id.uuidString, "conversation_id": conversation.uuidString,
                "job_id":"job", "base":"base", "patch_sha256":"digest", "action":"isolated_postgres",
                "expires_at": Date.now.timeIntervalSince1970 + 60, "checks":["bundle exec rspec"]] as [String: Any]]
        }
        StubRegistry.shared.set(host: host, status: 200, data: try JSONSerialization.data(withJSONObject: ["decisions":[row(personal),row(company)]]))
        let result = try await client(host).workerDecisions(account, company: company, token: "test")
        XCTAssertEqual(result.map(\.id), [id])
        XCTAssertTrue(try XCTUnwrap(result.first).needsReview)
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-AMOS-Tenant"), account.tenant.lowercased())
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-AMOS-User"), account.user.lowercased())
    }
    func testLoginErrorMapsWithoutLeakingServerDetails() async throws {
        let host = "login.test.invalid"
        StubRegistry.shared.set(host: host, status: 401,
            data: Data(#"{"code":"invalid_credentials","error":"internal server detail"}"#.utf8))
        do {
            _ = try await client(host).login(email: "host@example.invalid", password: "test-only")
            XCTFail("Expected a rejected login")
        } catch let failure as APIError {
            XCTAssertEqual(failure.loginSentence, "That email or password did not match.")
        }
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/auth/login")
        XCTAssertNil(request.url?.query)
    }
    func testSessionCreationUsesBearerAndActualBackendResponse() async throws {
        let host = "session.test.invalid"
        let id = UUID().uuidString
        let response: [String: Any] = ["session_id": id, "expires_in": 3600,
            "websocket_path": "/api/v1/companion/sessions/\(id)/events", "terms": ["AMOS"]]
        StubRegistry.shared.set(host: host, status: 201, data: try JSONSerialization.data(withJSONObject: response))
        let body = PlatformClient.SessionRequest(deviceModel: "iPhone17,2", osVersion: "26.0", echoCancel: true,
            speechAsset: "installed", bouncer: "unavailable", appVersion: "0.2.0 (2)")
        let created = try await client(host).createSession(body, accessToken: "test-only-token")
        XCTAssertEqual(created.sessionID, id)
        XCTAssertEqual(created.effectiveFollowUpSeconds, 8)
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-token")
        XCTAssertEqual(request.url?.path, "/api/v1/companion/sessions")
        XCTAssertNil(request.url?.query)
    }

    func testCodingListUsesAuthenticatedGETWithoutOpeningMeeting() async throws {
        let host = "coding-list.test.invalid"
        StubRegistry.shared.set(host: host, status: 200,
            data: Data(#"{"jobs":[{"id":"012345abcdef","title":"Fix the parser","provider":"amos-local","status":"running"}]}"#.utf8))
        let jobs = try await client(host).codingJobs(accessToken: "test-only-token")
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].providerLabel, "Local AMOS Lintel")
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/coding-jobs")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-token")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    }

    func testCodingReviewDecodesPlainPatchAndChecks() async throws {
        let host = "coding-detail.test.invalid"
        StubRegistry.shared.set(host: host, status: 200,
            data: Data(#"{"id":"012345abcdef","title":"Fix","provider":"amos-qwen","status":"completed","summary":"Checked the parser","checks":[{"command":"python -m unittest","status":"passed"}],"patch":"--- a/parser.py\n+++ b/parser.py\n+fixed"}"#.utf8))
        let job = try await client(host).codingJob(id: "012345abcdef", accessToken: "test-only-token")
        XCTAssertEqual(job.providerLabel, "AMOS Lintel")
        XCTAssertEqual(job.checks.first?.status, "passed")
        XCTAssertEqual(job.patch, "--- a/parser.py\n+++ b/parser.py\n+fixed")
        XCTAssertEqual(StubRegistry.shared.request(host: host)?.url?.path, "/api/v1/coding-jobs/012345abcdef")
    }

    func testCodingReviewRejectsPathTraversalBeforeRequest() async throws {
        let host = "coding-path.test.invalid"
        do {
            _ = try await client(host).codingJob(id: "../auth/login", accessToken: "test-only-token")
            XCTFail("Expected invalid identifier")
        } catch let failure as APIError { XCTAssertEqual(failure.code, "invalid_job_id") }
        XCTAssertNil(StubRegistry.shared.request(host: host))
    }

    func testCodingReviewPreservesForbiddenAndDoesNotDecodePrivateContent() async throws {
        let host = "coding-denied.test.invalid"
        StubRegistry.shared.set(host: host, status: 403, data: Data(#"{"code":"forbidden"}"#.utf8))
        do {
            _ = try await client(host).codingJob(id: "012345abcdef", accessToken: "test-only-token")
            XCTFail("Expected rejected review")
        } catch let failure as APIError { XCTAssertEqual(failure.status, 403) }
    }

    func testCodingReviewRejectsMismatchedResponseIdentity() async throws {
        let host = "coding-mismatch.test.invalid"
        StubRegistry.shared.set(host: host, status: 200,
            data: Data(#"{"id":"111111111111","title":"Other","provider":"amos-local","status":"queued","summary":"","checks":[],"patch":null}"#.utf8))
        do {
            _ = try await client(host).codingJob(id: "012345abcdef", accessToken: "test-only-token")
            XCTFail("Expected a mismatched response rejection")
        } catch let failure as APIError { XCTAssertEqual(failure.code, "invalid_job_response") }
    }
}

private final class MemoryLoginStorage: LoginStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var value: StoredLogin?
    func read() throws -> StoredLogin? { lock.lock(); defer { lock.unlock() }; return value }
    func save(_ login: StoredLogin) throws { lock.lock(); defer { lock.unlock() }; value = login }
    func clear() { lock.lock(); defer { lock.unlock() }; value = nil }
}

extension PlatformRequestTests {
    private func accountFixture(company: String, user: String, refresh: String) -> LoginResponse {
        LoginResponse(userID: user, tenantID: company, tenantSlug: company, role: "member",
            tenants: [CompanyMembership(userID: "user-a", tenantID: "company-a", tenantName: "Company A", tenantSlug: "a", role: "member", isActive: true),
                      CompanyMembership(userID: "user-b", tenantID: "company-b", tenantName: "Company B", tenantSlug: "b", role: "member", isActive: true)],
            accessToken: "disposable-access", refreshToken: refresh, expiresIn: 3600)
    }
    func testContextUsesNoStoreAndCompanyBearer() async throws {
        let host = "context.test.invalid"
        let response = try OperatorContextTests.fixture()
        let json: [String: Any] = ["schema":response.schema,"tenant_id":"company-a", "workspace":["schema":"amos.workflow_workspace.v1", "tenant_id":"company-a", "mode":"focused", "revision":1,"package_keys":[],"catalog":[]], "specialists":[], "truncated":false]
        StubRegistry.shared.set(host: host, status: 200, data: try JSONSerialization.data(withJSONObject: json))
        let context = try await client(host).operatorContext(accessToken: "disposable-company-token")
        try context.validate(company: "company-a")
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/companion/operator-context")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer disposable-company-token")
        XCTAssertNil(request.url?.query)
    }
    func testExplicitCompanySwitchPinsTargetMembership() async throws {
        let host = "switch.test.invalid"
        let original = accountFixture(company: "company-a", user: "user-a", refresh: "original-refresh")
        let target = accountFixture(company: "company-b", user: "user-b", refresh: "target-refresh")
        StubRegistry.shared.set(host: host, status: 200, data: try JSONEncoder().encode(target))
        let storage = MemoryLoginStorage()
        let auth = CompanyAuth(api: client(host), storage: storage)
        try await auth.store(original)
        let switched = try await auth.switchCompany(to: original.tenants[1])
        XCTAssertEqual(switched.tenantID, "company-b")
        XCTAssertEqual(try storage.read()?.response.userID, "user-b")
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.url?.path, "/api/v1/auth/switch-tenant")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer disposable-access")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: body) as? [String:String])?["tenant_id"], "company-b")
    }
    func testWrongCompanySwitchResponseCannotReplaceCredentials() async throws {
        let host = "wrong-switch.test.invalid"
        let original = accountFixture(company: "company-a", user: "user-a", refresh: "original-refresh")
        StubRegistry.shared.set(host: host, status: 200, data: try JSONEncoder().encode(original))
        let storage = MemoryLoginStorage()
        let auth = CompanyAuth(api: client(host), storage: storage)
        try await auth.store(original)
        do { _ = try await auth.switchCompany(to: original.tenants[1]); XCTFail("Wrong target accepted") }
        catch let error as APIError { XCTAssertEqual(error.code, "company_mismatch") }
        XCTAssertEqual(try storage.read()?.response.tenantID, "company-a")
    }
}

extension PlatformRequestTests {
    func testSpeechWaitAllowsTheOwnedQueueButOtherDownloadsKeepTheirBudget() async throws {
        let host = "voice-wait.test.invalid", session = UUID().uuidString, response = UUID().uuidString
        StubRegistry.shared.set(host: host, status: 200, data: Data([1,0,2,0]))
        let api = client(host)
        _ = try await api.conversationSpeech(sessionID: session, responseID: response, part: 2, voice: .american, token: "test-only")
        let speech = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(speech.timeoutInterval, 90)
        XCTAssertEqual(speech.url?.path, "/api/v1/companion/sessions/\(session)/responses/\(response)/speech")
        XCTAssertEqual(speech.value(forHTTPHeaderField: "Authorization"), "Bearer test-only")
        let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(speech.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), ["format":"wav", "part":"2", "voice":"af_bella"])
        _ = try await api.protectedData(path: "/api/v1/files/example", token: "test-only")
        XCTAssertEqual(StubRegistry.shared.request(host: host)?.timeoutInterval, 60)
    }

    func testSpeechRejectsUnsafeIdentifiersAndOutOfRangePartsBeforeSendingBearer() async {
        let host = "voice-unsafe.test.invalid", id = UUID().uuidString
        for (session, response, part) in [("../auth/login",id,0),(id,"https://elsewhere.example",0),(id,id,-1),(id,id,100)] {
            do {
                _ = try await client(host).conversationSpeech(sessionID: session, responseID: response, part: part, voice: .british, token: "test-only")
                XCTFail("Unsafe speech path accepted")
            } catch let error as APIError { XCTAssertEqual(error.code, "invalid_speech_request") }
            catch { XCTFail("Unexpected error") }
        }
        XCTAssertNil(StubRegistry.shared.request(host: host))
    }

    func testConversationCreateUsesFrozenBodyAndDoesNotRequireMeetingExpiry() async throws {
        let host = "conversation.test.invalid", id = UUID().uuidString
        let json: [String: Any] = ["session_id":id,"mode":"conversation","model":"included",
            "websocket_path":"/api/v1/companion/sessions/\(id)/events","voice":true,
            "speech_path":"/api/v1/companion/sessions/\(id)/responses/{response_id}/speech"]
        StubRegistry.shared.set(host: host, status: 201, data: try JSONSerialization.data(withJSONObject: json))
        let response = try await client(host).conversationSession(token: "disposable", voice: .american)
        XCTAssertEqual(response.mode, "conversation")
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: body), ["mode":"conversation", "voice":"af_bella"])
    }
    func testOAuthRefreshUsesOAuthEndpointAndPreservesCompanyPinAndKeyID() async throws {
        let host = "oauth-refresh.test.invalid"
        var original = accountFixture(company: "company-a", user: "user-a", refresh: "old")
        original.oauthClientID = "public-client"; original.approvalKeyID = "device-key-id"
        StubRegistry.shared.set(host: host, path: "/oauth/token", status: 200,
            data: Data(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#.utf8))
        let companies: [String:Any] = ["current_tenant_id":"company-a","tenants":try JSONSerialization.jsonObject(with: JSONEncoder().encode(original.tenants))]
        StubRegistry.shared.set(host: host, path: "/oauth/tenants", status: 200, data: try JSONSerialization.data(withJSONObject: companies))
        let storage = MemoryLoginStorage(), auth = CompanyAuth(api: client(host), storage: MemoryLoginStorage())
        _ = storage
        try await auth.store(original)
        let token = try await auth.token(force: true)
        XCTAssertEqual(token, "new-access")
        let restored = try await auth.restore()
        XCTAssertEqual(restored?.tenantID, "company-a")
        XCTAssertEqual(restored?.approvalKeyID, "device-key-id")
        XCTAssertEqual(restored?.oauthClientID, "public-client")
    }
    func testDownloadRejectsUntrustedPathBeforeSendingBearer() async {
        do {
            _ = try await client("unsafe-path.test.invalid").protectedData(path: "https://other.example/file", token: "disposable")
            XCTFail("Unsafe path accepted")
        } catch let error as APIError { XCTAssertEqual(error.code, "unsafe_path") }
        catch { XCTFail("Unexpected error") }
        XCTAssertNil(StubRegistry.shared.request(host: "unsafe-path.test.invalid"))
    }
}


extension PlatformRequestTests {
    func testAllFiveVoicesReachMeetingConversationAndStoredSpeech() async throws {
        for (voice, wireID) in [(CompanionVoice.amos, "Amos"), (.ames, "Ames"), (.ryan, "Ryan"),
                                (.american, "af_bella"), (.british, "bm_george")] {
            let host = "voice-\(UUID().uuidString.lowercased()).test.invalid"
            let id = UUID().uuidString
            let fixture: [String: Any] = ["session_id": id, "mode": "conversation", "expires_in": 3600,
                "websocket_path": "/api/v1/companion/sessions/\(id)/events", "voice": true]
            StubRegistry.shared.set(host: host, status: 201, data: try JSONSerialization.data(withJSONObject: fixture))
            let api = client(host)
            var meeting = PlatformClient.SessionRequest(deviceModel: "iPhone", osVersion: "26.5", echoCancel: true,
                speechAsset: "installed", bouncer: "unavailable", appVersion: "0.4.0 (24)")
            meeting.voice = voice.rawValue
            _ = try await api.createSession(meeting, accessToken: "fixture")
            let meetingRequest = try XCTUnwrap(StubRegistry.shared.request(host: host))
            let meetingBody = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(meetingRequest.httpBody)) as? [String: Any])
            XCTAssertEqual(meetingBody["voice"] as? String, wireID)

            _ = try await api.conversationSession(token: "fixture", voice: voice)
            let create = try XCTUnwrap(StubRegistry.shared.request(host: host))
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(create.httpBody))
            XCTAssertEqual(body, ["mode": "conversation", "voice": wireID])

            StubRegistry.shared.set(host: host, status: 200, data: Data([1, 0, 2, 0]))
            _ = try await api.conversationSpeech(sessionID: id, responseID: UUID().uuidString, part: 0, voice: voice, token: "fixture")
            let speech = try XCTUnwrap(StubRegistry.shared.request(host: host))
            let query = URLComponents(url: try XCTUnwrap(speech.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first(where: { $0.name == "voice" })?.value, wireID)
            XCTAssertEqual(speech.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            XCTAssertEqual(speech.timeoutInterval, 90)
        }
    }
}
