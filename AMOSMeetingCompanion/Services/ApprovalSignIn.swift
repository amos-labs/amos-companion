import Foundation
import CryptoKit
import AuthenticationServices
import UIKit
import Security
import LocalAuthentication

func base64URL(_ bytes: Data) -> String { bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
struct ApprovalInstallation {
    let id: String
    let publicKey: String
}
enum ApprovalKey {
    static let service = "com.amoslabs.meetingcompanion.approval-key"
    static func installation() throws -> ApprovalInstallation {
        if let id = UserDefaults.standard.string(forKey: "approval-key-id"),
           let publicKey = UserDefaults.standard.string(forKey: "approval-public-key") { return .init(id: id, publicKey: publicKey) }
        let id = UUID().uuidString
        let key = Curve25519.Signing.PrivateKey()
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error) else {
            throw APIError(status: 0, code: "approval_key_unavailable")
        }
        let attributes: [String: Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:service, kSecAttrAccount as String:id,
            kSecAttrAccessControl as String:control, kSecValueData as String:key.rawRepresentation,
            kSecAttrSynchronizable as String:false]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw APIError(status: Int(status), code: "approval_key_unavailable") }
        let publicKey = base64URL(key.publicKey.rawRepresentation)
        UserDefaults.standard.set(id, forKey: "approval-key-id"); UserDefaults.standard.set(publicKey, forKey: "approval-public-key")
        return .init(id: id, publicKey: publicKey)
    }
    static func sign(_ message: String, keyID: String, reason: String = "Confirm this AMOS decision") async throws -> String {
        try await Task.detached {
            let context = LAContext(); context.localizedReason = reason
            let query: [String: Any] = [kSecClass as String:kSecClassGenericPassword,
                kSecAttrService as String:service, kSecAttrAccount as String:keyID,
                kSecReturnData as String:true, kSecUseAuthenticationContext as String:context]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let bytes = result as? Data else { throw APIError(status: Int(status), code: "approval_cancelled") }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
            return base64URL(try key.signature(for: Data(message.utf8)))
        }.value
    }
}
struct OAuthTokens: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Double
    enum CodingKeys: String, CodingKey { case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in" }
}
struct OAuthCompanies: Decodable {
    let currentTenantID: String
    let tenants: [CompanyMembership]
    enum CodingKeys: String, CodingKey { case currentTenantID = "current_tenant_id", tenants }
}
struct ApprovalChallenge: Decodable {
    let challengeID: String
    let message: String
    let expiresAt: String
    enum CodingKeys: String, CodingKey { case challengeID = "challenge_id", expiresAt = "expires_at", message }
    func validate(approvalID: String, approve: Bool, company: String, user: String, now: Date = Date()) throws {
        let lines = message.components(separatedBy: "\n")
        let required = ["AMOS-DESKTOP-APPROVAL-V1", "challenge_id=\(challengeID)", "pending_id=\(approvalID)",
                        "decision=\(approve ? "approve" : "deny")", "tenant_id=\(company)", "user_id=\(user)"]
        let date = ISO8601DateFormatter()
        let plain = date.date(from: expiresAt)
        date.formatOptions.insert(.withFractionalSeconds)
        guard required.allSatisfy({ lines.contains($0) }), UUID(uuidString: challengeID) != nil,
              let expires = plain ?? date.date(from: expiresAt), expires > now, expires.timeIntervalSince(now) <= 180 else {
            throw APIError(status: 0, code: "invalid_approval_challenge")
        }
    }
}
extension PlatformClient {
    /// Companion's server requires the role's full consent grant. A continuity-only grant breaks hosted chat.
    func oauthConsentScopes() async throws -> String {
        var request = URLRequest(url:baseURL.appending(path:".well-known/oauth-authorization-server"),cachePolicy:.reloadIgnoringLocalAndRemoteCacheData,timeoutInterval:30)
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        let (data,response) = try await transport.data(for:request,delegate:PlatformRedirectGuard(origin:baseURL))
        struct Metadata: Decodable { let scopes_supported: [String] }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65536 else { throw APIError(status:0,code:"oauth_metadata") }
        let scopes = try JSONDecoder().decode(Metadata.self,from:data).scopes_supported
        guard !scopes.isEmpty, scopes.count <= 256, scopes.allSatisfy({ $0.range(of:"^[a-z_]+:[a-z_]+$",options:.regularExpression) != nil }) else { throw APIError(status:0,code:"oauth_metadata") }
        return Array(Set(scopes)).sorted().joined(separator:" ")
    }
    func oauthForm(_ fields: [String: String]) async throws -> OAuthTokens {
        var parts = URLComponents(); parts.queryItems = fields.map { .init(name: $0.key, value: $0.value) }
        var request = URLRequest(url: baseURL.appending(path: "oauth/token"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data((parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, code: "invalid_refresh_token")
        }
        return try JSONDecoder().decode(OAuthTokens.self, from: data)
    }
    func oauthIdentity(tokens: OAuthTokens, clientID: String, keyID: String) async throws -> LoginResponse {
        var request = URLRequest(url: baseURL.appending(path: "oauth/tenants"), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport.data(for: request, delegate: PlatformRedirectGuard(origin: baseURL))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(status: 401, code: "invalid_refresh_token") }
        let companies = try JSONDecoder().decode(OAuthCompanies.self, from: data)
        guard let membership = companies.tenants.first(where: { $0.tenantID == companies.currentTenantID && $0.isActive }) else { throw APIError(status: 403, code: "tenant_access_denied") }
        return LoginResponse(userID: membership.userID, tenantID: membership.tenantID, tenantSlug: membership.tenantSlug,
            role: membership.role, tenants: companies.tenants, accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken, expiresIn: tokens.expiresIn, oauthClientID: clientID, approvalKeyID: keyID)
    }
}

@MainActor final class BrowserSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    func cancel() { session?.cancel(); session = nil }
    func signIn(api: PlatformClient) async throws -> LoginResponse {
        let installation = try ApprovalKey.installation()
        let clientKey = "oauth-client-\(api.baseURL.absoluteString)"
        let clientID: String
        if let saved = UserDefaults.standard.string(forKey: clientKey) { clientID = saved }
        else {
            let body: [String: JSONValue] = ["client_name": .string("AMOS Companion iPhone"), "redirect_uris": .array([.string("amos-companion://oauth")]), "token_endpoint_auth_method": .string("none")]
            let reply: [String: JSONValue] = try await api.post("oauth/register", body: body)
            guard let id = reply["client_id"]?.string else { throw APIError(status: 0, code: "oauth_registration") }
            clientID = id; UserDefaults.standard.set(id, forKey: clientKey)
        }
        var random = Data(count: 32)
        let result = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard result == errSecSuccess else { throw APIError(status: 0, code: "oauth_random") }
        let verifier = base64URL(random), state = UUID().uuidString
        let scopes = try await api.oauthConsentScopes()
        var url = URLComponents(url: api.baseURL.appending(path: "oauth/authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = ["response_type":"code","client_id":clientID,"redirect_uri":"amos-companion://oauth",
            "code_challenge":base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),"code_challenge_method":"S256",
            "state":state,"scope":scopes, "desktop_approval_key_id":installation.id,"desktop_approval_public_key":installation.publicKey].map { .init(name: $0.key, value: $0.value) }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let browser = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: "amos-companion") { url, error in
                if let error { continuation.resume(throwing: error) }
                else if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: APIError(status: 0, code: "oauth_callback")) }
            }
            self.session = browser; browser.presentationContextProvider = self
            if !browser.start() { continuation.resume(throwing: APIError(status: 0, code: "oauth_start")) }
        }
        session = nil
        guard callback.scheme == "amos-companion", callback.host == "oauth",
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.queryItems?.first(where: { $0.name == "state" })?.value == state,
              let code = parts.queryItems?.first(where: { $0.name == "code" })?.value else { throw APIError(status: 0, code: "oauth_state") }
        let tokens = try await api.oauthForm(["grant_type":"authorization_code","client_id":clientID,"redirect_uri":"amos-companion://oauth","code_verifier":verifier,"code":code])
        return try await api.oauthIdentity(tokens: tokens, clientID: clientID, keyID: installation.id)
    }
}
