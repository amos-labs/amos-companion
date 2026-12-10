import Foundation

struct ConversationSession: Codable, Sendable {
    let sessionID: String
    let mode: String
    let websocketPath: String
    let speechPath: String?
    let voice: Bool?
    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", websocketPath = "websocket_path", speechPath = "speech_path"
        case mode, voice
    }
}
struct ConversationEvent: Decodable, Sendable {
    let schemaVersion: Int
    let eventID: UUID
    let sessionID: String
    let seq: Int?
    let live: Bool?
    let type: String
    let payload: [String: JSONValue]
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", eventID = "event_id", sessionID = "session_id"
        case seq, live, type, payload
    }
}
struct ConversationMessage: Codable, Identifiable, Equatable {
    let id: String
    let role: String
    var text: String
    var status: String
}
struct ConversationQuestion: Codable, Equatable {
    let id: String
    let text: String
    let options: [String]
}
struct ConversationApproval: Codable, Equatable {
    let id: String
    let sentence: String
}
struct ConversationFile: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let kind: String
    let downloadPath: String?
}
struct ConversationWork: Codable, Equatable, Identifiable {
    let id: String
    var title: String
    var status: String
    var sentence: String
}
struct ConversationState: Codable {
    var messages: [ConversationMessage] = []
    var lastServerSeq = 0
    var activeResponseID: String?
    var sending = false
    var activity: String?
    var question: ConversationQuestion?
    var approval: ConversationApproval?
    var files: [ConversationFile] = []
    var work: [ConversationWork] = []
    var notice: String?
    var highestGeneration = 0
    var isBusy: Bool { sending || activeResponseID != nil }
    mutating func submitted(_ text: String) {
        messages.append(.init(id: UUID().uuidString, role: "user", text: text, status: "sending"))
        sending = true; question = nil; notice = nil
    }
    func search(_ text: String) -> [ConversationMessage] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500 else { return [] }
        let tokens = trimmed.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return messages.filter { message in
            guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if tokens.isEmpty { return message.text.localizedCaseInsensitiveContains(trimmed) }
            return tokens.allSatisfy { message.text.localizedCaseInsensitiveContains($0) }
        }
    }
    /// Stored events advance the replay cursor; live audio never does.
    @discardableResult mutating func apply(_ event: ConversationEvent, sessionID: String) -> Bool {
        guard event.schemaVersion == 1, event.sessionID == sessionID else { return false }
        if event.live == true {
            guard event.seq == nil else { return false }
            return ["response.audio", "response.audio.done", "response.interrupted", "worker.decision_changed"].contains(event.type)
        }
        guard let seq = event.seq, seq == lastServerSeq + 1 else { return false }
        // Cursor is committed with the reduced state, including unknown future events.
        lastServerSeq = seq
        let p = event.payload
        switch event.type {
        case "response.begin":
            guard let id = p["response_id"]?.string else { break }
            activeResponseID = id; sending = false
            for index in messages.indices where messages[index].status == "sending" { messages[index].status = "sent" }
            if !messages.contains(where: { $0.id == id }) { messages.append(.init(id: id, role: "assistant", text: "", status: "streaming")) }
        case "response.text.delta":
            if let id = p["response_id"]?.string, let text = p["text"]?.string,
               let index = messages.firstIndex(where: { $0.id == id }), messages[index].text.count + text.count <= 200_000 {
                messages[index].text += text
            }
        case "response.done":
            if let id = p["response_id"]?.string {
                if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].status = p["status"]?.string ?? "completed" }
                if activeResponseID == id {
                    activeResponseID = nil; activity = nil
                    // A newer question may be queued while this old reply is
                    // being interrupted. Its acknowledgement is still pending.
                    if !messages.contains(where: { $0.role == "user" && $0.status == "sending" }) { sending = false }
                }
            }
        case "activity.begin": activity = p["label"]?.string
        case "activity.end":
            activity = nil
            if p["status"]?.string == "needs_approval" { notice = p["label"]?.string ?? "A decision is waiting for you." }
        case "session.rejected":
            sending = false; notice = p["sentence"]?.string ?? "AMOS could not accept that message."
            for index in messages.indices where messages[index].status == "sending" { messages[index].status = "not confirmed" }
        case "question.ask":
            if let id = p["question_id"]?.string, let text = p["question"]?.string,
               case .array(let values) = p["options"], (2...4).contains(values.count) {
                question = .init(id: id, text: text, options: values.compactMap(\.string))
            }
        case "approval.request":
            if let id = p["approval_id"]?.string, UUID(uuidString: id) != nil, let text = p["sentence"]?.string {
                approval = .init(id: id, sentence: text)
            }
        case "approval.clear":
            if p["approval_id"]?.string == approval?.id { approval = nil; notice = "Decision: \(p["outcome"]?.string ?? "recorded")." }
        case "work.started", "work.update":
            if let id = p["work_id"]?.string, let title = p["title"]?.string, let status = p["status"]?.string {
                let item = ConversationWork(id: id, title: title, status: status, sentence: p["sentence"]?.string ?? status.replacingOccurrences(of: "_", with: " "))
                if let index = work.firstIndex(where: { $0.id == id }) { work[index] = item } else { work.append(item) }
            }
        case "file.attached", "file.created":
            if let id = p["file_id"]?.string, let name = p["name"]?.string, let kind = p["kind"]?.string,
               !files.contains(where: { $0.id == id }) { files.append(.init(id: id, name: name, kind: kind, downloadPath: p["download_path"]?.string)) }
        default: break
        }
        return true
    }
}
