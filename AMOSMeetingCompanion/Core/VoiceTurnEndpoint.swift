import Foundation

/// A detector's brief silence is not necessarily the end of a question.
struct VoiceTurnEndpoint {
    private(set) var speechActive = false
    private(set) var speechBeginnings = 0
    private var quietSince: TimeInterval?
    private var transcriptAt: TimeInterval = 0
    private var final = false
    private var hasDetectorResults = false
    private var latestEndMS = -1

    /// A final punctuation mark may be the only boundary Apple supplies for
    /// a much longer provisional range. Keep its words provisional, but stop
    /// the next utterance from overlapping and erasing this one. Never invent
    /// a final transcript or pass punctuation through as a spoken command.
    mutating func applyPunctuationBoundary(_ span: TranscriptSpan, to parts: inout [Int: TranscriptSpan],
                                           at time: TimeInterval) -> Bool {
        guard span.isFinal, !span.hasSpokenContent, span.endMS > span.startMS,
              span.text.contains(where: { $0.isPunctuation }),
              let last = parts.values.max(by: { $0.startMS < $1.startMS }),
              !last.isFinal, last.startMS <= span.startMS, last.endMS >= span.endMS else { return false }
        parts[last.startMS] = TranscriptSpan(text: last.text, startMS: last.startMS, endMS: span.endMS, isFinal: false)
        // Use the shorter pause for a confirmed boundary. Active speech still
        // blocks submission and later word corrections can still replace it.
        transcript(final: true, at: time, endMS: span.endMS)
        return true
    }

    mutating func speech(_ active: Bool, at time: TimeInterval) {
        hasDetectorResults = true
        if active {
            if !speechActive { speechBeginnings += 1 }
            quietSince = nil
        }
        else if speechActive || quietSince == nil { quietSince = time }
        speechActive = active
    }
    mutating func transcript(final: Bool, at time: TimeInterval, endMS: Int? = nil) {
        transcriptAt = time
        self.final = final
        if !speechActive, quietSince == nil { quietSince = time }
        if let endMS, endMS > latestEndMS {
            latestEndMS = endMS
            // Some on-device models provide text without detector events.
            // New words extend the pause on that path, but revisions do not.
            if !hasDetectorResults { quietSince = time }
        }
    }
    func delay(for text: String, at time: TimeInterval) -> TimeInterval? {
        guard !speechActive, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let tail = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last.map(String.init) ?? ""
        let hanging = ["the", "a", "an", "to", "with", "for", "and", "or", "but", "of", "in", "on", "at", "from", "about", "my", "your", "our", "um", "uh", "erm"]
        let quiet = hanging.contains(tail) ? 2.2 : (final ? 1.0 : 1.6)
        let settled = transcriptAt + (final ? 0.3 : 1.0)
        return max(0, max((quietSince ?? transcriptAt) + quiet, settled) - time)
    }
}
