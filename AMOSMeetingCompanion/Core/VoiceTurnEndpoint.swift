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

    /// Some final callbacks consist of leftover punctuation and only a
    /// fragment of the same draft (for example ", you." after "Can you
    /// check?"). Keep that draft provisional so real corrections still win.
    /// Never use this recovery for decisions, wake or stop handling.
    static func spokenRevision(_ span: TranscriptSpan, in parts: [Int: TranscriptSpan]) -> TranscriptSpan {
        guard span.isFinal, span.hasSpokenContent else { return span }
        let text = span.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = text.replacingOccurrences(of: #"^[.,…]+\s+(?=\p{L})"#,
                                              with: "", options: .regularExpression)
        guard clean != text || text.hasSuffix("..") else { return span }
        if let draft = parts.values.max(by: { $0.startMS < $1.startMS }),
           !draft.isFinal, draft.startMS <= span.startMS, span.endMS < draft.endMS {
            let original = draft.text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            let fragment = clean.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            if !fragment.isEmpty, original.count > fragment.count,
               (0...(original.count - fragment.count)).contains(where: {
                   original[$0..<($0 + fragment.count)].elementsEqual(fragment)
               }) {
                return TranscriptSpan(text: draft.text, startMS: draft.startMS, endMS: span.endMS, isFinal: false)
            }
        }
        return TranscriptSpan(text: clean, startMS: span.startMS, endMS: span.endMS, isFinal: true)
    }

    mutating func speech(_ active: Bool, at time: TimeInterval) {
        if active {
            hasDetectorResults = true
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
    private static let hanging: Set<Substring> = [
        "the", "a", "an", "to", "with", "for", "and", "or", "but", "of", "in", "on", "at", "from",
        "about", "my", "your", "our", "um", "uh", "erm", "because", "if", "then", "whether"
    ]

    func delay(for text: String, at time: TimeInterval, conversational: Bool = false,
               input: MicrophonePause = MicrophonePause()) -> TimeInterval? {
        guard !speechActive else { return nil }
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard let tail = words.last else { return nil }
        let incomplete = Self.hanging.contains(tail) || phrase.hasSuffix("…") || phrase.hasSuffix("...") ||
            phrase.hasSuffix(",") || phrase.hasSuffix("—") ||
            ["you check", "can you", "could you", "would you", "i want", "i need"].contains(words.suffix(2).joined(separator: " "))
        // Keep deliberate pauses for approvals, wake phrases and fragments.
        // Only ordinary requests take the shorter path. An active detector
        // still wins over every timeout, including a punctuation boundary.
        let quiet: TimeInterval
        let settle: TimeInterval
        if incomplete || !conversational {
            quiet = incomplete ? 2.2 : (final ? 1.0 : 1.6)
            settle = final ? 0.3 : 1.0
        } else if final {
            quiet = input.recentlyQuiet ? 0.32 : 0.55
            settle = 0.2
        } else {
            quiet = 1.05
            settle = 0.75
        }
        let deadline = max((quietSince ?? transcriptAt) + quiet, transcriptAt + settle)
        let resumed = conversational && input.waitingForWords(after: latestEndMS)
        return max(resumed ? 0.15 : 0, deadline - time)
    }
}
