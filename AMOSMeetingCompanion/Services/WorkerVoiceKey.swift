import Foundation
import CryptoKit
import Security

struct WorkerVoiceCertificate: Codable, Equatable, Sendable {
    let public_key: String
    let issued_at: Int64
    let expires_at: Int64
    let signature: String
    static func message(scope: ContinuityScope, installation: UUID, publicKey: String, issued: Int64, expires: Int64) -> String {
        "AMOS-ISOLATED-POSTGRES-VOICE-KEY-V1\ntenant_id=\(scope.tenant.uuidString.lowercased())\nuser_id=\(scope.user.uuidString.lowercased())\ninstallation_id=\(installation.uuidString.lowercased())\npublic_key=\(publicKey)\nissued_at=\(issued)\nexpires_at=\(expires)"
    }
}
struct WorkerVoiceMaterial: Codable {
    let installation: UUID
    let privateKey: Data
    let certificate: WorkerVoiceCertificate
}
@MainActor protocol WorkerVoiceKeyStorage {
    func load(scope: ContinuityScope, installation: UUID) throws -> WorkerVoiceMaterial?
    func save(_ material: WorkerVoiceMaterial, scope: ContinuityScope) throws
    func delete(scope: ContinuityScope, installation: UUID)
}
struct DeviceWorkerVoiceKeys: WorkerVoiceKeyStorage {
    func load(scope: ContinuityScope, installation: UUID) throws -> WorkerVoiceMaterial? { try WorkerVoiceKey.load(scope:scope,installation:installation) }
    func save(_ material: WorkerVoiceMaterial, scope: ContinuityScope) throws { try WorkerVoiceKey.save(material,scope:scope) }
    func delete(scope: ContinuityScope, installation: UUID) { WorkerVoiceKey.delete(scope:scope,installation:installation) }
}
enum WorkerVoiceKey {
    static let service = "com.amoslabs.companion.worker-only-voice-key"
    static func account(scope: ContinuityScope, installation: UUID) -> String {
        let value = "\(scope.origin)|\(scope.tenant)|\(scope.user)|\(installation)"
        return SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    private static func query(scope: ContinuityScope, installation: UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,
         kSecAttrAccount as String:account(scope:scope,installation:installation),kSecAttrSynchronizable as String:false]
    }
    static func load(scope: ContinuityScope, installation: UUID, now: Date = Date()) throws -> WorkerVoiceMaterial? {
        var q = query(scope:scope,installation:installation); q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw APIError(status:Int(status),code:"worker_key_locked") }
        let material = try JSONDecoder().decode(WorkerVoiceMaterial.self,from:data)
        guard material.installation == installation, material.certificate.expires_at > Int64(now.timeIntervalSince1970),
              material.certificate.issued_at <= Int64(now.timeIntervalSince1970),
              material.certificate.expires_at - material.certificate.issued_at <= 30 * 86400 else { return nil }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation:material.privateKey)
        guard base64URL(key.publicKey.rawRepresentation) == material.certificate.public_key else { throw APIError(status:0,code:"invalid_worker_key") }
        return material
    }
    static func save(_ material: WorkerVoiceMaterial, scope: ContinuityScope) throws {
        let q = query(scope:scope,installation:material.installation)
        let data = try JSONEncoder().encode(material)
        let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = q; insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(insert as CFDictionary,nil)
            guard added == errSecSuccess else { throw APIError(status:Int(added),code:"worker_key_unavailable") }
        } else if status != errSecSuccess { throw APIError(status:Int(status),code:"worker_key_unavailable") }
    }
    static func delete(scope: ContinuityScope, installation: UUID) { SecItemDelete(query(scope:scope,installation:installation) as CFDictionary) }
}

struct WorkerChoiceChallenge: Decodable, Sendable {
    let message: String
    let challenge: String
    let until: Int64
    func validate(scope: ContinuityScope, installation: UUID, decision: WorkerDecision, choice: String, now: Date = Date()) throws {
        let current = Int64(now.timeIntervalSince1970)
        guard decision.spec.conversation_id == scope.conversation, decision.spec.action == "isolated_postgres",
              decision.validVoiceBinding, decision.needsReview, ["approved","declined"].contains(choice),
              let binding = decision.spec.binding, binding.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              challenge.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              until > current, until <= current+120, until <= Int64(decision.spec.expires_at) else {
            throw APIError(status:0,code:"invalid_worker_challenge")
        }
        let exact = "AMOS-WORKER-DECISION-V1\ntenant_id=\(scope.tenant.uuidString.lowercased())\nuser_id=\(scope.user.uuidString.lowercased())\ninstallation_id=\(installation.uuidString.lowercased())\naction_id=\(decision.id.uuidString.lowercased())\nbinding=\(binding)\nchoice=\(choice)\nuntil=\(until)"
        guard message == exact else { throw APIError(status:0,code:"invalid_worker_challenge") }
    }
}

extension WorkerDecision {
    /// The daemon hashes Python's compact, ensure_ascii JSON array, including surrogate pairs.
    var validVoiceBinding: Bool {
        guard spec.version == 1, spec.device_id != nil, spec.action == "isolated_postgres",
              spec.job_id.range(of:"^[0-9a-f]{12}$",options:.regularExpression) != nil,
              spec.base.range(of:"^(?:[0-9a-f]{40}|[0-9a-f]{64})$",options:.regularExpression) != nil,
              spec.patch_sha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              spec.expires_at.isFinite, spec.expires_at >= 0, spec.expires_at <= Date().timeIntervalSince1970+86400,
              let binding = spec.binding, !spec.checks.isEmpty, spec.checks.count <= 32,
              spec.checks.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }),
              let data = try? JSONSerialization.data(withJSONObject:[spec.job_id,spec.base,spec.patch_sha256,spec.checks],options:.withoutEscapingSlashes),
              let json = String(data:data,encoding:.utf8) else { return false }
        var ascii = ""
        for scalar in json.unicodeScalars {
            let value = scalar.value
            if value <= 0x7e { ascii.unicodeScalars.append(scalar) }
            else if value <= 0xffff { ascii += String(format:"\\u%04x",value) }
            else {
                let offset = value - 0x10000
                ascii += String(format:"\\u%04x\\u%04x",0xd800 + (offset >> 10),0xdc00 + (offset & 0x3ff))
            }
        }
        return SHA256.hash(data:Data(ascii.utf8)).map { String(format:"%02x",$0) }.joined() == binding
    }
}

struct WorkerChoiceSubmission: Encodable {
    let choice: String
    let binding: String
    let until: Int64
    let challenge: String
    let signature: String
    let voice_key: WorkerVoiceCertificate?
}

struct WorkerVoiceReview: Equatable {
    enum Phase { case reading, awaiting }
    let nonce: UUID
    let decision: WorkerDecision
    let scope: ContinuityScope
    var phase: Phase = .reading
    var until: Date
    static func choice(_ text: String) -> String? {
        let normalized = text.lowercased().components(separatedBy:.whitespacesAndNewlines.union(.punctuationCharacters)).filter { !$0.isEmpty }.joined(separator:" ")
        if ["yes","approve","yes approve","approve this check","yes approve this check"].contains(normalized) { return "approved" }
        if ["no","decline","no decline","decline this check","no decline this check"].contains(normalized) { return "declined" }
        return nil
    }
    func readback(company: String) -> String {
        "For \(company), job \(decision.spec.job_id). The request is an isolated disposable PostgreSQL test database to run these exact checks: \(decision.spec.checks.joined(separator:". ")). After the readback, say approve this check, or decline this check."
    }
}
