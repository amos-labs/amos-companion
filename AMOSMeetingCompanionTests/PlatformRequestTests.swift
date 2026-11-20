import XCTest
@testable import AMOSMeetingCompanion

private final class StubRegistry: @unchecked Sendable {
    static let shared = StubRegistry()
    private let lock = NSLock()
    private var stubs: [String: (Int, Data)] = [:]
    private var requests: [String: URLRequest] = [:]
    func set(host: String, status: Int, data: Data) {
        lock.lock(); defer { lock.unlock() }; stubs[host] = (status, data)
    }
    func receive(_ request: URLRequest) -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }
        let host = request.url!.host!; requests[host] = request
        return stubs[host] ?? (500, Data())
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
        XCTAssertEqual(jobs[0].providerLabel, "Home Qwen")
        let request = try XCTUnwrap(StubRegistry.shared.request(host: host))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/coding-jobs")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-token")
        XCTAssertNil(request.httpBody)
    }

    func testCodingReviewDecodesPlainPatchAndChecks() async throws {
        let host = "coding-detail.test.invalid"
        StubRegistry.shared.set(host: host, status: 200,
            data: Data(#"{"id":"012345abcdef","title":"Fix","provider":"amos-qwen","status":"completed","summary":"Checked the parser","checks":[{"command":"python -m unittest","status":"passed"}],"patch":"--- a/parser.py\n+++ b/parser.py\n+fixed"}"#.utf8))
        let job = try await client(host).codingJob(id: "012345abcdef", accessToken: "test-only-token")
        XCTAssertEqual(job.providerLabel, "AMOS Intelligence")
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
