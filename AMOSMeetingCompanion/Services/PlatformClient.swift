import Foundation
import Security

struct CompanyMembership: Codable, Identifiable, Sendable {
    let userID: String
    let tenantID: String
    let tenantName: String
    let tenantSlug: String
    let role: String
    let isActive: Bool
    var id: String { tenantID }
    enum CodingKeys: String, CodingKey {
        case userID = "user_id", tenantID = "tenant_id", tenantName = "tenant_name"
        case tenantSlug = "tenant_slug", role, isActive = "is_active"
    }
}

struct LoginResponse: Codable, Sendable {
    let userID: String
    let tenantID: String
    let tenantSlug: String
    let role: String
    let tenants: [CompanyMembership]
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval
    var oauthClientID: String? = nil
    var approvalKeyID: String? = nil
    enum CodingKeys: String, CodingKey {
        case userID = "user_id", tenantID = "tenant_id", tenantSlug = "tenant_slug", role, tenants
        case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in"
        case oauthClientID, approvalKeyID
    }
}

struct APIError: Error, Sendable {
    let status: Int
    let code: String
    var sentence: String? = nil
    var loginSentence: String {
        switch code {
        case "invalid_credentials": return "That email or password did not match."
        case "account_disabled": return "This account is deactivated. Ask your company admin."
        case "no_active_tenant": return "This account is not on a company yet."
        default: return "AMOS could not sign you in. Try again."
        }
    }
    var invalidatesLogin: Bool { ["token_revoked", "invalid_refresh_token"].contains(code) }
}

struct PlatformClient: Sendable {
    let baseURL: URL
    let transport: URLSession
    init(baseURL: URL, transport: URLSession = .shared) { self.baseURL = baseURL; self.transport = transport }
    static var configured: PlatformClient {
        let value = Bundle.main.object(forInfoDictionaryKey: "AMOSPlatformURL") as? String ?? ""
        let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines))
        return PlatformClient(baseURL: url?.scheme == "https" ? url! : URL(string: "https://app.amoslabs.com")!)
    }
    struct SessionRequest: Encodable {
        let deviceModel: String
        let osVersion: String
        let echoCancel: Bool
        let speechAsset: String
        let bouncer: String
        let appVersion: String
        var voice: String? = nil
        enum CodingKeys: String, CodingKey {
            case deviceModel = "device_model", osVersion = "os_version", echoCancel = "echo_cancel"
            case speechAsset = "speech_asset", bouncer, appVersion = "app_version", voice
        }
    }
    struct SessionResponse: Codable, Sendable {
        let sessionID: String
        let expiresIn: Int
        let followUpSeconds: Int?
        let terms: [String]?
        let websocketPath: String
        var effectiveFollowUpSeconds: Int { followUpSeconds ?? 8 }
        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", expiresIn = "expires_in", websocketPath = "websocket_path"
            case followUpSeconds = "follow_up_seconds", terms
        }
    }
    func login(email: String, password: String, tenantID: String? = nil) async throws -> LoginResponse {
        var body = ["email": email, "password": password]
        if let tenantID { body["tenant_id"] = tenantID }
        return try await post("api/v1/auth/login", body: body)
    }
    func refresh(_ token: String) async throws -> LoginResponse {
        try await post("api/v1/auth/refresh", body: ["refresh_token": token])
    }
    func operatorContext(accessToken: String) async throws -> OperatorContext {
        var request = URLRequest(url: baseURL.appending(path: "api/v1/companion/operator-context"),
                                 cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        guard baseURL.scheme == "https", baseURL.host != nil else { throw APIError(status: 0, code: "invalid_host") }
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, code: "context_unavailable")
        }
        return try JSONDecoder().decode(OperatorContext.self, from: data)
    }
    func switchCompany(_ tenantID: String, accessToken: String) async throws -> LoginResponse {
        try await post("api/v1/auth/switch-tenant", body: ["tenant_id": tenantID], token: accessToken)
    }
    func createSession(_ body: SessionRequest, accessToken: String) async throws -> SessionResponse {
        try await post("api/v1/companion/sessions", body: body, token: accessToken)
    }
    func post<Body: Encodable, Response: Decodable>(_ path: String, body: Body, token: String? = nil, account: WorkerAccount? = nil) async throws -> Response {
        guard baseURL.scheme == "https", baseURL.host != nil else { throw APIError(status: 0, code: "invalid_host") }
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: 30)
        try account?.pin(&request)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                           code: parsed?["code"] as? String ?? "request_failed", sentence: parsed?["error"] as? String)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
    func eventSocket(_ session: SessionResponse, accessToken: String) throws -> URLSessionWebSocketTask {
        guard let url = Self.socketURL(base: baseURL, path: session.websocketPath, sessionID: session.sessionID) else {
            throw APIError(status: 0, code: "invalid_socket_path")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return transport.webSocketTask(with: request)
    }
    static func socketURL(base: URL, path: String, sessionID: String) -> URL? {
        guard base.scheme == "https", base.host != nil, UUID(uuidString: sessionID) != nil,
              path == "/api/v1/companion/sessions/\(sessionID)/events" else { return nil }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.scheme = "wss"; parts?.path = path; parts?.query = nil; parts?.fragment = nil
        return parts?.url
    }
}

struct StoredLogin: Codable, Sendable {
    let host: String
    let response: LoginResponse
    let expiresAt: Date
}

enum LoginKeychain {
    private static let service = "com.amoslabs.meetingcompanion.session"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "company-login", kSecAttrSynchronizable as String: false]
    }
    static func read() throws -> StoredLogin? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw APIError(status: Int(status), code: "keychain") }
        return try JSONDecoder().decode(StoredLogin.self, from: data)
    }
    static func save(_ login: StoredLogin) throws {
        let attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(login),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let insert = query.merging(attributes) { _, value in value }
            let result = SecItemAdd(insert as CFDictionary, nil)
            guard result == errSecSuccess else { throw APIError(status: Int(result), code: "keychain") }
        } else if status != errSecSuccess { throw APIError(status: Int(status), code: "keychain") }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}

protocol LoginStorage: Sendable {
    func read() throws -> StoredLogin?
    func save(_ login: StoredLogin) throws
    func clear()
}
struct DeviceLoginStorage: LoginStorage {
    func read() throws -> StoredLogin? { try LoginKeychain.read() }
    func save(_ login: StoredLogin) throws { try LoginKeychain.save(login) }
    func clear() { LoginKeychain.clear() }
}

/// Serializes refresh rotation so concurrent API calls cannot reuse a refresh token.
actor CompanyAuth {
    let api: PlatformClient
    private let storage: any LoginStorage
    private var login: StoredLogin?
    private var refreshing: Task<LoginResponse, Error>?
    init(api: PlatformClient, storage: any LoginStorage = DeviceLoginStorage()) { self.api = api; self.storage = storage }
    func restore() throws -> LoginResponse? {
        let stored = try storage.read()
        guard stored?.host == api.baseURL.absoluteString else { return nil }
        login = stored
        return stored?.response
    }
    func store(_ response: LoginResponse) throws {
        let stored = StoredLogin(host: api.baseURL.absoluteString, response: response,
                                 expiresAt: Date().addingTimeInterval(response.expiresIn))
        try storage.save(stored)
        login = stored
    }
    func token(force: Bool = false) async throws -> String {
        guard let login else { throw APIError(status: 401, code: "invalid_refresh_token") }
        if !force, login.expiresAt.timeIntervalSinceNow > 60 { return login.response.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task { try await self.refreshAndStore(expected: login) }
        refreshing = task
        defer { refreshing = nil }
        do {
            return try await task.value.accessToken
        } catch {
            guard self.login?.response.refreshToken == login.response.refreshToken else { throw CancellationError() }
            if let error = error as? APIError, error.invalidatesLogin { clear() }
            throw error
        }
    }
    private func refreshAndStore(expected: StoredLogin) async throws -> LoginResponse {
        let response: LoginResponse
        if let clientID = expected.response.oauthClientID, let keyID = expected.response.approvalKeyID {
            let tokens = try await api.oauthForm(["grant_type":"refresh_token","client_id":clientID,"refresh_token":expected.response.refreshToken])
            response = try await api.oauthIdentity(tokens: tokens, clientID: clientID, keyID: keyID)
        } else { response = try await api.refresh(expected.response.refreshToken) }
        guard login?.response.refreshToken == expected.response.refreshToken else { throw CancellationError() }
        guard response.userID == expected.response.userID, response.tenantID == expected.response.tenantID else {
            clear(); throw APIError(status: 401, code: "invalid_refresh_token")
        }
        try store(response)
        return response
    }
    func switchCompany(to membership: CompanyMembership) async throws -> LoginResponse {
        let accessToken = try await token()
        guard let expected = login else { throw CancellationError() }
        guard expected.response.tenants.contains(where: { $0.isActive && $0.tenantID == membership.tenantID && $0.userID == membership.userID }) else {
            throw APIError(status: 403, code: "tenant_access_denied")
        }
        let response: LoginResponse
        if let clientID = expected.response.oauthClientID, let keyID = expected.response.approvalKeyID {
            let tokens: OAuthTokens = try await api.post("oauth/switch-tenant", body: ["tenant_id":membership.tenantID], token: accessToken)
            response = try await api.oauthIdentity(tokens: tokens, clientID: clientID, keyID: keyID)
        } else { response = try await api.switchCompany(membership.tenantID, accessToken: accessToken) }
        guard login?.response.refreshToken == expected.response.refreshToken else { throw CancellationError() }
        guard membership.isActive, response.tenantID == membership.tenantID, response.userID == membership.userID else {
            throw APIError(status: 0, code: "company_mismatch")
        }
        refreshing?.cancel(); refreshing = nil
        try store(response)
        return response
    }
    func clear() { refreshing?.cancel(); refreshing = nil; login = nil; storage.clear() }
}
