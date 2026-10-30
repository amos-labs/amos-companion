import Foundation

/// Section 10 envelope. Unknown event types and JSON fields remain decodable.
enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try box.decode([JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .string(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .bool(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .null: try box.encodeNil()
        }
    }
}

extension JSONValue {
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var integer: Int? { if case .number(let value) = self, value.isFinite, abs(value) < 1e15 { return Int(value) }; return nil }
}

/// The deployed server omits tenant_id, actor_id and sent_at on inbound frames.
struct ServerEvent: Decodable, Sendable {
    let schemaVersion: Int
    let eventID: UUID
    let sessionID: String
    let seq: Int
    let type: String
    let payload: [String: JSONValue]
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", eventID = "event_id", sessionID = "session_id"
        case seq, type, payload
    }
    func decodedPayload<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(payload))
    }
}

struct CompanionEvent: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let eventID: UUID
    let sessionID: String
    let tenantID: String
    let actorID: String
    let seq: Int
    let sentAt: String
    let type: String
    let payload: [String: JSONValue]
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", eventID = "event_id", sessionID = "session_id"
        case tenantID = "tenant_id", actorID = "actor_id", sentAt = "sent_at"
        case seq, type, payload
    }
}

/// Session-scoped text outbox. Production disk protection/reconnect replay is a later integration.
struct EventLedger: Codable {
    private(set) var nextSequence = 1
    private(set) var pending: [CompanionEvent] = []
    private var received: Set<UUID> = []
    mutating func make(type: String, payload: [String: JSONValue] = [:], session: String,
                       tenant: String, actor: String) -> CompanionEvent {
        let event = CompanionEvent(schemaVersion: 1, eventID: UUID(), sessionID: session,
                                   tenantID: tenant, actorID: actor, seq: nextSequence,
                                   sentAt: Date().ISO8601Format(), type: type, payload: payload)
        nextSequence += 1
        pending.append(event)
        return event
    }
    mutating func acknowledge(through sequence: Int) { pending.removeAll { $0.seq <= sequence } }
    mutating func accept(_ event: CompanionEvent, session: String, tenant: String) -> Bool {
        guard event.schemaVersion == 1, event.sessionID == session, event.tenantID == tenant else { return false }
        return received.insert(event.eventID).inserted
    }
}
