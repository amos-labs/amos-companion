import Foundation

struct PresentationCard: Equatable, Sendable, Identifiable {
    enum Block: String, Sendable { case markdown, decision }
    let id: String
    let block: Block
    let title: String
    let text: String
}

/// Only the backend's current typed card contract is rendered. No remote HTML or URLs execute.
struct PresentationState: Equatable, Sendable {
    private(set) var card: PresentationCard?
    mutating func receive(type: String, payload: [String: JSONValue]) {
        switch type {
        case "display.present":
            guard let id = payload["display_id"]?.string, UUID(uuidString: id) != nil,
                  let rawBlock = payload["block"]?.string,
                  let block = PresentationCard.Block(rawValue: rawBlock),
                  let title = payload["title"]?.string, title.count <= 1000,
                  let text = payload["text"]?.string, text.count <= 20_000 else { return }
            card = PresentationCard(id: id, block: block, title: title, text: text)
        case "display.clear":
            if payload["display_id"] == .null || payload["display_id"]?.string == card?.id { card = nil }
        default: break
        }
    }
    mutating func hide() { card = nil }
}
