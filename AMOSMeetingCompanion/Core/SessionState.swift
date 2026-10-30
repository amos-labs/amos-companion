import Foundation

enum CaptureState: String, Codable, Sendable {
    case idle, preparing, capturing, paused, reconnecting, ended
}

enum DialogueState: String, Codable, Sendable {
    case following, addressed, preparingReply = "preparing reply", speaking, interrupted
}

struct Approval: Codable, Equatable, Identifiable, Sendable {
    let approvalID: String
    let scopeVersion: Int
    let sentence: String
    var id: String { approvalID }
    enum CodingKeys: String, CodingKey {
        case approvalID = "approval_id", scopeVersion = "scope_version", sentence
    }
}

struct SessionSnapshot: Codable, Sendable {
    let capture: CaptureState
    let dialogue: DialogueState
    let pendingApproval: Approval?
    enum CodingKeys: String, CodingKey {
        case capture, dialogue, pendingApproval = "approval"
    }
}

/// Presentation state only. The platform remains authoritative for decisions and work.
struct SessionState: Equatable, Sendable {
    var capture: CaptureState = .idle
    var dialogue: DialogueState = .following
    var approval: Approval?
    var decisionPending = false
    var connectionLost = false
    private(set) var locallyPaused = false

    var isOpen: Bool { ![.idle, .ended].contains(capture) }
    var word: String {
        if locallyPaused || capture == .paused { return "Paused" }
        if connectionLost || capture == .reconnecting { return "Reconnecting" }
        switch capture {
        case .idle, .ended: return "Start"
        case .preparing: return "Preparing"
        default:
            switch dialogue {
            case .following, .interrupted: return "Listening"
            case .addressed: return "Hearing you"
            case .preparingReply: return "Thinking"
            case .speaking: return "Speaking"
            }
        }
    }

    var detail: String {
        switch word {
        case "Listening": return "Say “Hey AMOS” or tap to ask."
        case "Hearing you": return "I heard you. Go ahead."
        case "Thinking": return "Working on your request."
        case "Speaking": return "Tap to interrupt."
        case "Paused": return "Your microphone is off."
        case "Preparing": return "Getting your meeting ready."
        case "Reconnecting": return "Restoring your connection."
        default: return "Your meeting companion."
        }
    }
    mutating func waitForNextRequest() { dialogue = .following }

    mutating func prepare() { self = SessionState(capture: .preparing) }
    mutating func ready() {
        connectionLost = false
        guard !locallyPaused else { return }
        capture = .capturing
        dialogue = .following
    }
    mutating func pause() {
        locallyPaused = true
        capture = .paused
        dialogue = .following
    }
    mutating func resume() {
        locallyPaused = false
        capture = connectionLost ? .reconnecting : .capturing
        dialogue = .following
    }
    mutating func address() {
        guard capture == .capturing, !connectionLost, !locallyPaused else { return }
        dialogue = .addressed
    }
    mutating func disconnect() {
        connectionLost = true
        if !locallyPaused { capture = .reconnecting }
    }
    mutating func reconcile(_ snapshot: SessionSnapshot) {
        connectionLost = false
        capture = locallyPaused ? .paused : snapshot.capture
        dialogue = locallyPaused ? .following : snapshot.dialogue
        approval = snapshot.pendingApproval
        decisionPending = false
    }
    mutating func requestApproval(_ incoming: Approval) {
        if let current = approval {
            guard incoming.id == current.id, incoming.scopeVersion > current.scopeVersion else { return }
        }
        approval = incoming
        decisionPending = false
    }
    mutating func clearApproval(id: String, scopeVersion: Int) {
        guard approval?.id == id, approval?.scopeVersion == scopeVersion else { return }
        approval = nil
        decisionPending = false
    }
    mutating func end() { self = SessionState(capture: .ended) }
}

enum Addressing {
    static func isOnlyWakePhrase(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:hey[\s,]+)?amos[\s,.!?]*$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func isWakePhrase(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:hey[\s,]+)?amos(?:\b|[,.:!?])"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
