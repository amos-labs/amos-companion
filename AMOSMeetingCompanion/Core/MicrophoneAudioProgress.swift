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

/// A hint for the transcriber when it batches several seconds of speech.
/// This never submits a turn or decides which words to use. Measure time on
/// the audio clock, so delayed UI callbacks cannot invent a quiet interval.
struct MicrophonePause {
    private var previousMS: Int?
    private var lastSoundMS: Int?
    private var soundMS = 0
    private var noiseFloor = 0.0
    private var voicedThroughMS: Int?
    private var promptedMS: Int?

    /// Some recognizers deliver a batch only after a flush. Give a final
    /// result credit for the pause we already measured on that same tap.
    var recentlyQuiet: Bool {
        guard let previousMS, let promptedMS else { return false }
        return previousMS - promptedMS <= 650 && lastSoundMS == nil
    }

    /// When the detector is silent, speech may have resumed while the
    /// recognizer is still reporting the earlier phrase. A sustained signal
    /// can postpone a draft, never send one or hold it indefinitely in noise.
    func waitingForWords(after endMS: Int) -> Bool {
        guard let previousMS, let voicedThroughMS, endMS >= 0 else { return false }
        return voicedThroughMS > endMS + 100 && previousMS - voicedThroughMS < 1600 &&
            previousMS - endMS < 4000
    }

    mutating func observe(level: Double, through ms: Int) -> Bool {
        // Small converter tails can share a millisecond with the preceding
        // buffer. Do not erase the pause or count that audio twice.
        if let previousMS, ms <= previousMS { return false }
        defer { previousMS = ms }
        guard let previousMS, ms - previousMS <= 350 else {
            lastSoundMS = nil
            soundMS = 0
            noiseFloor = 0
            voicedThroughMS = nil
            promptedMS = nil
            return false
        }
        // Follow the low envelope, falling immediately on quieter buffers
        // and rising by at most 0.04 per second. A steady vent must not
        // count as endless speech, or a sustained vowel as a pause.
        noiseFloor = min(0.16, level, noiseFloor + Double(ms - previousMS) * 0.00004)
        if level > max(0.025, noiseFloor * 1.6) {
            if let lastSoundMS, ms - lastSoundMS > 340 { soundMS = 0 }
            soundMS += min(100, ms - previousMS)
            lastSoundMS = ms
            if soundMS >= 100 { voicedThroughMS = ms }
            return false
        }
        guard let lastSoundMS, ms - lastSoundMS >= 1050 else { return false }
        self.lastSoundMS = nil
        defer { soundMS = 0 }
        guard soundMS >= 120 else { return false }
        promptedMS = ms
        return true
    }
}

/// A stalled SpeechAnalyzer call must not keep a turn on "Hearing you".
/// Keep at most one flush in flight, including when its caller times out.
@MainActor
final class SpeechFinalization {
    private var pending: Task<Void, Never>?
    private var failure: Error?
    private var capture = UUID()
    private var hintInFlight = false
    private var hintedThrough = -1

    /// A missed hint is harmless. A normal submission still gets its own
    /// bounded finalization if the hint did not cover the latest words.
    func requestHint(through endMS: Int, _ flush: @escaping @MainActor () async throws -> Void) {
        guard pending == nil, endMS > hintedThrough else { return }
        let expected = capture
        start(hint: true) { [weak self] in
            try await flush()
            // The result stream may lag a successful flush. A second flush
            // of the same audio can make Speech reject a still-live stream.
            if self?.capture == expected { self?.hintedThrough = endMS }
        }
    }

    private func start(hint: Bool, flush: @escaping @MainActor () async throws -> Void) {
        let expected = capture
        failure = nil
        hintInFlight = hint
        pending = Task { [weak self] in
            guard !Task.isCancelled, self?.capture == expected else { return }
            do { try await flush() }
            catch { if !hint && self?.capture == expected { self?.failure = error } }
            if self?.capture == expected {
                self?.pending = nil
                self?.hintInFlight = false
            }
        }
    }

    func wait(through endMS: Int, timeout: Duration = .milliseconds(1200),
              finalizedThrough: () -> Int, flush: @escaping @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        if finalizedThrough() >= endMS { return }
        let expected = capture
        var needsFlush = pending == nil || hintInFlight

        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            try Task.checkCancellation()
            guard capture == expected else { throw CancellationError() }
            if finalizedThrough() >= endMS { return }
            if needsFlush && pending == nil && hintedThrough < endMS {
                start(hint: false, flush: flush)
                needsFlush = false
            }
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
        hintInFlight = false
        hintedThrough = -1
        failure = nil
    }
}
