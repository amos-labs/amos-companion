import Foundation
import FoundationModels

@MainActor protocol PrivateConversationEngine: AnyObject {
    var available: Bool { get }
    func respond(_ text: String, partial: @escaping @MainActor (String) -> Void) async throws
    func reset()
}

/// Explicitly the on-device system model. Private mode has no hosted fallback or persistence.
@MainActor final class OnDeviceConversation: PrivateConversationEngine {
    private var session: LanguageModelSession?
    var available: Bool { if case .available = SystemLanguageModel.default.availability { return true }; return false }
    func reset() { session = nil }
    func respond(_ text: String, partial: @escaping @MainActor (String) -> Void) async throws {
        guard available else { throw APIError(status:0,code:"private_model_unavailable") }
        if session == nil {
            session = LanguageModelSession(model:SystemLanguageModel.default,instructions:"You are AMOS, a concise, thoughtful assistant. This conversation is private and runs only on this device. You have no access to company records, worker jobs, web services, or tools. Be clear about those limits.")
        }
        guard let session, !session.isResponding else { throw APIError(status:0,code:"private_model_busy") }
        for try await snapshot in session.streamResponse(to:text) {
            try Task.checkCancellation(); partial(snapshot.content)
        }
    }
}
