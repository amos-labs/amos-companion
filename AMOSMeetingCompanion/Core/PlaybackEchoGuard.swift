import Foundation

/// Speech results may arrive after playback ends. Compare capture timestamps,
/// rather than using the UI's current Speaking state, to reject speaker echo.
struct PlaybackEchoGuard {
    private struct Window {
        let start: Int
        var end: Int?
        var text: String
    }
    private var windows: [Window] = []

    mutating func begin(at milliseconds: Int, text: String) {
        if windows.last?.end == nil, !windows.isEmpty { end(at: milliseconds) }
        windows.append(.init(start: max(0, milliseconds - 100), text: text))
        if windows.count > 32 { windows.removeFirst(windows.count - 32) }
    }
    mutating func update(text: String) {
        guard !windows.isEmpty, !text.isEmpty else { return }
        windows[windows.count - 1].text = text
    }
    mutating func end(at milliseconds: Int) {
        guard !windows.isEmpty, windows[windows.count - 1].end == nil else { return }
        windows[windows.count - 1].end = max(windows[windows.count - 1].start, milliseconds)
    }
    func accepts(start: Int, end: Int, text: String, echoCancelled: Bool, explicitlyAddressed: Bool) -> Bool {
        for window in windows where end > window.start && start < (window.end.map { $0 + 250 } ?? Int.max) {
            // Even an echo-cancelled route can leak recognisable output.
            if Self.isEcho(text, of: window.text, minimumWords: explicitlyAddressed ? 3 : 1) { return false }
            // The acoustic tail filters matching echo, not a fresh question.
            // Allow a small capture/playback timestamp skew at the boundary.
            let beganDuringOutput = window.end.map { start < $0 - 100 } ?? true
            if !echoCancelled && !explicitlyAddressed && beganDuringOutput { return false }
        }
        return true
    }
    private static func isEcho(_ text: String, of spoken: String, minimumWords: Int) -> Bool {
        let heard = tokens(text), source = tokens(spoken)
        guard heard.count >= minimumWords, source.count >= heard.count else { return false }
        return (0...(source.count - heard.count)).contains { start in
            Array(source[start..<(start + heard.count)]) == heard
        }
    }
    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}

/// Shared by the serial tap and the main actor. These are the exact timestamps
/// assigned to analyzer input, so delayed transcription retains its provenance.
final class SpeechInputClock: @unchecked Sendable {
    let sampleRate: Int64
    private let lock = NSLock()
    private var frames: Int64 = 0
    init(sampleRate: Int64) { precondition(sampleRate > 0); self.sampleRate = sampleRate }
    func advance(frames count: Int64) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let start = frames; frames += count; return start
    }
    var milliseconds: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(frames * 1000 / sampleRate)
    }
}
