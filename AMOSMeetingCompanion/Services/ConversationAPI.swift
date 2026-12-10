import Foundation

final class PlatformRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let origin: URL
    init(origin: URL) { self.origin = origin }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, (try? ViewerReference(url: url, platform: origin)) != nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}
struct AttachedFileReply: Decodable {
    let fileID: String
    let name: String
    let kind: String
    let truncated: Bool?
    let warnings: [String]?
    enum CodingKeys: String, CodingKey { case fileID = "file_id"; case name, kind, truncated, warnings }
}
extension PlatformClient {
    private struct ConversationCreate: Encodable {
        var mode = "conversation"
        let voice: String
        let continuity_id: String?
        let device_id: String?
        let clear_after: Int64?
        let model: String?
        let shared_context: Bool?
    }
    func conversationSession(token: String, voice: CompanionVoice = .selected(), link: ContinuityLink? = nil) async throws -> ConversationSession {
        if let link { try validateContinuityScope(link.scope) }
        let body = ConversationCreate(voice:voice.rawValue,continuity_id:link?.scope.conversation.uuidString.lowercased(),
            device_id:link?.device.uuidString.lowercased(),clear_after:link?.clearAfter,model:link?.model.rawValue,shared_context:link?.sharedContext)
        return try await post("api/v1/companion/sessions", body: body, token: token, account: link?.scope.account)
    }
    func conversationSocket(_ session: ConversationSession, token: String, account: WorkerAccount? = nil) throws -> URLSessionWebSocketTask {
        guard session.mode == "conversation", let url = Self.socketURL(base: baseURL, path: session.websocketPath, sessionID: session.sessionID) else {
            throw APIError(status: 0, code: "invalid_socket_path")
        }
        var request = URLRequest(url: url); request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try account?.pin(&request)
        return transport.webSocketTask(with: request)
    }
    func protectedData(path: String, token: String, query: [URLQueryItem] = [], limit: Int = 32 * 1024 * 1024, timeout: TimeInterval = 60, account: WorkerAccount? = nil) async throws -> (Data, HTTPURLResponse) {
        guard path.hasPrefix("/api/v1/"), !path.hasPrefix("//"), !path.contains("?"), !path.contains("#"), !path.contains(".."),
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw APIError(status: 0, code: "unsafe_path") }
        parts.path = path; parts.queryItems = query.isEmpty ? nil : query; parts.fragment = nil
        guard let url = parts.url, (try? ViewerReference(url: url, platform: baseURL)) != nil else { throw APIError(status: 0, code: "unsafe_path") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        try account?.pin(&request)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization"); request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, code: "request_failed") }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError(status: http.statusCode, code: http.statusCode == 503 ? "voice_unavailable" : "request_failed")
        }
        guard data.count <= limit else { throw APIError(status: 0, code: "file_too_large") }
        return (data, http)
    }
    func conversationSpeech(sessionID: String, responseID: String, part: Int, voice: CompanionVoice, token: String, account: WorkerAccount? = nil) async throws -> (Data, HTTPURLResponse) {
        guard UUID(uuidString: sessionID) != nil, UUID(uuidString: responseID) != nil,
              (0..<100).contains(part) else { throw APIError(status: 0, code: "invalid_speech_request") }
        return try await protectedData(path: "/api/v1/companion/sessions/\(sessionID)/responses/\(responseID)/speech", token: token,
            query: [.init(name: "format", value: "wav"), .init(name: "part", value: String(part)), .init(name: "voice", value: voice.rawValue)],
            limit: 12 * 1024 * 1024, timeout: 90, account: account)
    }
    func attachConversationFile(sessionID: String, name: String, data: Data, token: String, account: WorkerAccount? = nil) async throws -> AttachedFileReply {
        guard UUID(uuidString: sessionID) != nil, data.count <= 10 * 1024 * 1024 else { throw APIError(status: 0, code: "file_too_large") }
        let boundary = "AMOS-\(UUID().uuidString)"
        let safeName = name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(data); body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: baseURL.appending(path: "api/v1/companion/sessions/\(sessionID)/files"), timeoutInterval: 90)
        try account?.pin(&request)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (bytes, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, code: "file_upload_failed")
        }
        return try JSONDecoder().decode(AttachedFileReply.self, from: bytes)
    }
}
