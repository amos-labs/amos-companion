import Foundation

struct CodingJobSummary: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let provider: String
    let status: String
    var providerLabel: String { codingProviderLabel(provider) }
}

struct CodingJobReview: Decodable, Identifiable, Sendable {
    struct Check: Decodable, Sendable {
        let command: String
        let status: String
    }
    let id: String
    let title: String
    let provider: String
    let status: String
    let summary: String
    let checks: [Check]
    let patch: String?
    var providerLabel: String { codingProviderLabel(provider) }
}

private func codingProviderLabel(_ provider: String) -> String {
    switch provider {
    case "amos-local": "Local AMOS Lintel"
    case "amos-qwen", "amos-owned": "AMOS Lintel"
    default: provider
    }
}

struct WorkerDecision: Decodable, Identifiable, Sendable, Equatable {
    struct Spec: Decodable, Sendable, Equatable {
        let action_id: UUID
        let conversation_id: UUID
        let job_id: String
        let base: String
        let patch_sha256: String
        let checks: [String]
        let action: String
        let expires_at: TimeInterval
        var binding: String? = nil
        var device_id: UUID? = nil
        var version: Int? = nil
    }
    let spec: Spec
    let status: String
    var id: UUID { spec.action_id }
    var needsReview: Bool { status == "pending" && spec.expires_at > Date.now.timeIntervalSince1970 }
    var inProgress: Bool { needsReview || ["approved", "worker_received", "action_applied"].contains(status) }
    var statusLabel: String { WorkerDecisionStatus.label(needsReview || status != "pending" ? status : "expired") }
}

struct WorkerAccount: Equatable, Sendable {
    let tenant: String
    let user: String
}

extension PlatformClient {
    func codingJobs(accessToken: String) async throws -> [CodingJobSummary] {
        struct Listing: Decodable { let jobs: [CodingJobSummary] }
        let listing: Listing = try await codingGet("api/v1/coding-jobs", accessToken: accessToken)
        return listing.jobs
    }

    func codingJob(id: String, accessToken: String) async throws -> CodingJobReview {
        guard id.count == 12, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw APIError(status: 0, code: "invalid_job_id")
        }
        let job: CodingJobReview = try await codingGet("api/v1/coding-jobs/\(id)", accessToken: accessToken)
        guard job.id == id else { throw APIError(status: 0, code: "invalid_job_response") }
        return job
    }

    func workerCompany(_ account: WorkerAccount, token: String) async throws -> UUID {
        struct Identity: Decodable { let tenant_id: UUID; let user_id: UUID; let company_conversation_id: UUID }
        let identity: Identity = try await codingGet("api/v1/continuity/identity", accessToken: token, account: account)
        guard identity.tenant_id == UUID(uuidString: account.tenant), identity.user_id == UUID(uuidString: account.user)
        else { throw APIError(status: 403, code: "company_mismatch") }
        return identity.company_conversation_id
    }

    func workerDecisions(_ account: WorkerAccount, company: UUID, token: String) async throws -> [WorkerDecision] {
        struct Listing: Decodable { let decisions: [WorkerDecision] }
        let result: Listing = try await codingGet("api/v1/worker-decisions", accessToken: token, account: account)
        return result.decisions.filter { $0.spec.conversation_id == company && $0.spec.action == "isolated_postgres" }
    }

    private func codingGet<Response: Decodable>(_ path: String, accessToken: String, account: WorkerAccount? = nil) async throws -> Response {
        guard baseURL.scheme == "https", baseURL.host != nil else { throw APIError(status: 0, code: "invalid_host") }
        var request = URLRequest(url: baseURL.appending(path: path), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let account {
            request.setValue(account.tenant.lowercased(), forHTTPHeaderField: "X-AMOS-Tenant")
            request.setValue(account.user.lowercased(), forHTTPHeaderField: "X-AMOS-User")
        }
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                           code: parsed?["code"] as? String ?? "request_failed")
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}
