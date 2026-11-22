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
    case "amos-local": "Home Qwen"
    case "amos-qwen": "AMOS Intelligence"
    default: provider
    }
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

    private func codingGet<Response: Decodable>(_ path: String, accessToken: String) async throws -> Response {
        guard baseURL.scheme == "https", baseURL.host != nil else { throw APIError(status: 0, code: "invalid_host") }
        var request = URLRequest(url: baseURL.appending(path: path), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                           code: parsed?["code"] as? String ?? "request_failed")
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}
