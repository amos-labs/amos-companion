import Foundation

/// Route activation, engine startup and the first-buffer watchdog share one
/// recovery attempt. Never splice two recordings or retry a secure readback.
struct MicrophoneStartup {
    private(set) var available: Bool
    init(allowed: Bool = true) { available = allowed }

    mutating func takeRetry(position: Int) -> Bool {
        guard available, position == 0 else { return false }
        available = false
        return true
    }
}

/// Silence still advances the audio clock. A stopped tap or converter does not.
struct MicrophoneAudioProgress {
    enum Action: Equatable { case wait, restartInput, fail }

    let allowStartupRetry: Bool
    private var lastPosition = 0
    private var samplesWithoutProgress = 0
    private var retried = false

    init(allowStartupRetry: Bool = true) {
        self.allowStartupRetry = allowStartupRetry
    }

    mutating func check(position: Int) -> Action {
        if position > lastPosition {
            lastPosition = position
            samplesWithoutProgress = 0
            return .wait
        }
        samplesWithoutProgress += 1
        guard samplesWithoutProgress >= 3 else { return .wait }
        // Once words could have been captured, ending the run is safer than
        // silently stitching together a turn across a missing audio interval.
        guard allowStartupRetry, lastPosition == 0, !retried else { return .fail }
        retried = true
        samplesWithoutProgress = 0
        return .restartInput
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
