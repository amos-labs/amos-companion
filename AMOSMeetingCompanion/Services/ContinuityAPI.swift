import Foundation

extension WorkerAccount {
    func pin(_ request: inout URLRequest) throws {
        guard let tenantID = UUID(uuidString: tenant), let userID = UUID(uuidString: user) else {
            throw APIError(status: 0, code: "invalid_account")
        }
        request.setValue(tenantID.uuidString.lowercased(), forHTTPHeaderField: "X-AMOS-Tenant")
        request.setValue(userID.uuidString.lowercased(), forHTTPHeaderField: "X-AMOS-User")
    }
}

extension PlatformClient {
    func validateContinuityScope(_ scope: ContinuityScope) throws {
        guard scope.origin == baseURL.absoluteString, baseURL.scheme == "https", baseURL.user == nil, baseURL.password == nil else {
            throw APIError(status:0,code:"scope_origin_mismatch")
        }
    }
    func continuityGet<T: Decodable>(_ path: String, account: WorkerAccount, token: String, query: [URLQueryItem] = []) async throws -> T {
        let (data, _) = try await protectedData(path: "/api/v1/" + path, token: token, query: query, limit: 6 * 1024 * 1024, account: account)
        return try JSONDecoder().decode(T.self, from: data)
    }
    func continuityIdentity(account: WorkerAccount, token: String) async throws -> ContinuityIdentity {
        let result: ContinuityIdentity = try await continuityGet("continuity/identity", account: account, token: token)
        try result.validate(account)
        return result
    }
    func continuityEvents(scope: ContinuityScope, after: Int64, token: String) async throws -> ContinuityPage {
        try validateContinuityScope(scope)
        return try await continuityGet("continuity/events", account: scope.account, token: token,
            query: [.init(name: "conversation_id", value: scope.conversation.uuidString.lowercased()), .init(name: "after", value: String(after))])
    }
    func continuityJobs(scope: ContinuityScope, token: String) async throws -> [WorkerReport] {
        try validateContinuityScope(scope)
        struct Listing: Decodable { let jobs: [WorkerReport] }
        let reply: Listing = try await continuityGet("continuity/jobs", account: scope.account, token: token,
            query: [.init(name: "conversation_id", value: scope.conversation.uuidString.lowercased())])
        guard reply.jobs.allSatisfy({ $0.conversation_id == scope.conversation }) else { throw APIError(status: 403, code: "company_mismatch") }
        return reply.jobs
    }
    func workerDecision(_ id: UUID, account: WorkerAccount, token: String) async throws -> WorkerDecision {
        let result: WorkerDecision = try await continuityGet("worker-decisions/\(id.uuidString.lowercased())", account: account, token: token)
        guard result.id == id else { throw APIError(status:0,code:"invalid_worker_result") }
        return result
    }
    /// The outbox persists these exact bytes and UUID; retries cannot turn a forget into a new write.
    func appendContinuityEvent(_ data: Data, scope: ContinuityScope, token: String) async throws {
        try validateContinuityScope(scope)
        let event = try JSONDecoder().decode(ContinuityEvent.self, from: data)
        guard event.conversation_id == scope.conversation, event.kind == "forget", event.text == "", event.target != nil,
              data.count <= 65536 else { throw APIError(status: 0, code: "invalid_event") }
        var request = URLRequest(url: baseURL.appending(path: "api/v1/continuity/events"), timeoutInterval: 30)
        try scope.account.pin(&request)
        request.httpMethod = "POST"; request.httpBody = data
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (_, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, code: "forget_unconfirmed")
        }
    }
}
