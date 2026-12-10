import Foundation
import CryptoKit

enum ContinuityStream: String, CaseIterable, Identifiable, Sendable { case company, personal, coding, `private`; var id: String { rawValue } }
enum ContinuityModelChoice: String, Codable, CaseIterable, Identifiable, Sendable { case included, frontier; var id: String { rawValue } }

struct ContinuityScope: Codable, Hashable, Sendable {
    let origin: String
    let tenant: UUID
    let user: UUID
    let conversation: UUID
    var account: WorkerAccount { .init(tenant: tenant.uuidString.lowercased(), user: user.uuidString.lowercased()) }
    var key: String {
        SHA256.hash(data: Data("\(origin)|\(tenant)|\(user)|\(conversation)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct ContinuityIdentity: Decodable, Sendable {
    let tenant_id: UUID
    let user_id: UUID
    let company_conversation_id: UUID
    let personal_conversation_id: UUID
    let coding_conversation_id: UUID?
    let approval_installation_id: UUID?
    func validate(_ account: WorkerAccount) throws {
        guard tenant_id == UUID(uuidString: account.tenant), user_id == UUID(uuidString: account.user),
              company_conversation_id == Self.conversation("company", tenant: tenant_id, user: user_id),
              personal_conversation_id == Self.conversation("personal", tenant: tenant_id, user: user_id),
              coding_conversation_id == nil || coding_conversation_id == Self.conversation("coding", tenant: tenant_id, user: user_id) else {
            throw APIError(status: 403, code: "company_mismatch")
        }
    }
    static func conversation(_ kind: String, tenant: UUID, user: UUID) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("amos-continuity-v1/\(kind)/\(tenant.uuidString.lowercased())/\(user.uuidString.lowercased())".utf8)).prefix(16))
        return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
    }
}

struct ContinuityEvent: Codable, Identifiable, Equatable, Sendable {
    let event_id: UUID
    let conversation_id: UUID
    let device_id: UUID
    var topic_id: String
    var project: String?
    var supersedes: UUID?
    var kind: String
    var turn_id: String?
    let created_at: Int64
    var text: String?
    var target: UUID?
    var id: UUID { event_id }
    func tombstone() -> Self {
        .init(event_id: event_id, conversation_id: conversation_id, device_id: device_id, topic_id: "", kind: "forgotten", created_at: created_at)
    }
}
struct ContinuityRow: Codable, Identifiable, Equatable, Sendable {
    let seq: Int64
    let event: ContinuityEvent
    var id: UUID { event.id }
}
struct ContinuityPage: Decodable, Sendable { let more: Bool; let events: [ContinuityRow] }
struct ContinuityLink: Codable, Equatable, Sendable {
    let scope: ContinuityScope
    let device: UUID
    let clearAfter: Int64
    let model: ContinuityModelChoice
    // Optional for compatibility with saved links from before shared recall.
    var sharedContext: Bool? = nil
}

struct WorkerReport: Decodable, Identifiable, Sendable {
    struct Check: Decodable, Sendable {
        let command: String
        let status: String
        let exit_code: Int?
        let examples: Int?
    }
    let device_id: UUID
    let conversation_id: UUID
    let job_id: String
    let revision: Int
    let status: String
    let stage: String
    let summary: String
    let patch_sha256: String?
    let checks: [Check]
    var reported_at: String? = nil
    var last_instruction: String? = nil
    var id: String { "\(device_id)/\(job_id)" }
    var active: Bool { !["completed", "failed", "cancelled", "closed", "result_verified", "check_failed"].contains(status) }
    var reportDate: Date? {
        guard let reported_at else { return nil }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from:reported_at) ?? ISO8601DateFormatter().date(from:reported_at)
    }
}

enum WorkerDecisionStatus {
    static func label(_ status: String) -> String {
        switch status {
        case "pending": return "Needs your decision"
        case "approved": return "Approved — waiting for workstation"
        case "worker_received": return "Workstation received approval — starting check"
        case "action_applied": return "Isolated test database ran — verifying checks"
        case "result_verified": return "Approved checks passed"
        case "check_failed": return "Verification failed"
        case "environment_blocked": return "Environment still blocked"
        case "declined": return "Declined"
        case "expired": return "Expired"
        default: return "Waiting for an updated status"
        }
    }
}
