import Foundation

/// Silence still advances the audio clock. A stopped tap or converter does not.
struct MicrophoneAudioProgress {
    private var lastPosition = 0
    private var samplesWithoutProgress = 0

    mutating func stalled(at position: Int) -> Bool {
        if position > lastPosition {
            lastPosition = position
            samplesWithoutProgress = 0
        } else {
            samplesWithoutProgress += 1
        }
        return samplesWithoutProgress >= 3
    }
}

/// A stalled SpeechAnalyzer call must not keep a turn on "Hearing you".
/// Keep at most one flush in flight, including when its caller times out.
@MainActor
final class SpeechFinalization {
    private var pending: Task<Void, Never>?
    private var failure: Error?
    private var capture = UUID()

    func wait(through endMS: Int, timeout: Duration = .milliseconds(1200),
              finalizedThrough: () -> Int, flush: @escaping @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        if finalizedThrough() >= endMS { return }
        let expected = capture
        if pending == nil {
            failure = nil
            pending = Task { [weak self] in
                do { try await flush() }
                catch { if self?.capture == expected { self?.failure = error } }
                if self?.capture == expected { self?.pending = nil }
            }
        }

        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            try Task.checkCancellation()
            guard capture == expected else { throw CancellationError() }
            if finalizedThrough() >= endMS { return }
            if let failure { throw failure }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard capture == expected else { throw CancellationError() }
        if finalizedThrough() < endMS { throw RoomAudioError.finalization }
    }

    func reset() {
        capture = UUID()
        pending?.cancel()
        pending = nil
        failure = nil
    }
}
