import Foundation

/// A detector's brief silence is not necessarily the end of a question.
struct VoiceTurnEndpoint {
    private var speechActive = false
    private var quietSince: TimeInterval?
    private var transcriptAt: TimeInterval = 0
    private var final = false

    mutating func speech(_ active: Bool, at time: TimeInterval) {
        if active { quietSince = nil }
        else if speechActive || quietSince == nil { quietSince = time }
        speechActive = active
    }
    mutating func transcript(final: Bool, at time: TimeInterval) {
        transcriptAt = time; self.final = final
        if !speechActive, quietSince == nil { quietSince = time }
    }
    func delay(for text: String, at time: TimeInterval) -> TimeInterval? {
        guard !speechActive, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let tail = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
        let hanging = ["the", "a", "an", "to", "with", "for", "and", "or", "but", "of", "in", "on", "at", "from", "about", "my", "your", "our"]
        let quiet = hanging.contains(tail) ? 2.2 : (final ? 1.0 : 1.6)
        let settled = transcriptAt + (final ? 0.3 : 1.0)
        return max(0, max((quietSince ?? transcriptAt) + quiet, settled) - time)
    }
}
