import Foundation

struct PresentationCard: Codable, Equatable, Sendable, Identifiable {
    enum Block: String, Codable, Sendable { case markdown, decision, html }
    let id: String
    let block: Block
    let title: String
    let text: String
    var render: String? = nil
}

/// Only the backend's current typed card contract is rendered. No remote HTML or URLs execute.
struct PresentationState: Codable, Equatable, Sendable {
    private(set) var card: PresentationCard?
    mutating func receive(type: String, payload: [String: JSONValue]) {
        switch type {
        case "display.present":
            guard let id = payload["display_id"]?.string, UUID(uuidString: id) != nil,
                  let rawBlock = payload["block"]?.string,
                  let block = PresentationCard.Block(rawValue: rawBlock),
                  let title = payload["title"]?.string, title.count <= 1000,
                  let text = payload["text"]?.string, text.utf8.count <= 24 * 1024 else { return }
            let render = payload["render"]?.string
            guard block != .html || render == "sandboxed_frame" else { return }
            card = PresentationCard(id: id, block: block, title: title, text: text, render: render)
        case "display.clear":
            if payload["display_id"] == .null || payload["display_id"]?.string == card?.id { card = nil }
        default: break
        }
    }
    mutating func hide() { card = nil }
}
