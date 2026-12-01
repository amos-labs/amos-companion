import AVFoundation

/// Plays only platform PCM, using the same audio engine/session as capture.
@MainActor
final class PlatformPCMPlayer {
    var onEvent: ((String, [String: JSONValue]) -> Void)?
    var onStarted: (() -> Void)?
    var onFinished: ((Bool) -> Void)?
    var onInterrupted: ((String) -> Void)?
    var onStopped: (() -> Void)?
    var onLevel: ((Double) -> Void)?
    private var voiceGain = PCMVoiceGain()
    private let maximumFrames: Int
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let pace: SpeechPace?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private(set) var order = PlaybackOrder()
    private var scheduled = 0
    private var finished = 0
    private var done = false
    private var heardNonzero = false
    private var gap: Task<Void, Never>?
    private var cap: Task<Void, Never>?
    private var first = false
    var isSpeaking: Bool { first && !order.stopped }

    init(engine: AVAudioEngine, maximumFrames: Int = 250, pace: SpeechPace? = nil) {
        self.maximumFrames = maximumFrames; self.pace = pace
        order = PlaybackOrder(maximumFrames: maximumFrames)
        engine.attach(player)
        engine.attach(timePitch)
        timePitch.rate = (pace ?? SpeechPace.selected()).playbackRate
        timePitch.bypass = timePitch.rate == 1
        timePitch.pitch = 0
        timePitch.overlap = 16
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
    }
    @discardableResult func begin(id: String, generation: Int, notifyServerOnReplacement: Bool = true) -> Bool {
        guard generation > order.generation else { return false }
        if !order.stopped { interrupt(reason: "correction", notifyServer: notifyServerOnReplacement) }
        player.stop()
        timePitch.rate = (pace ?? SpeechPace.selected()).playbackRate
        timePitch.bypass = timePitch.rate == 1
        _ = order.begin(id: id, generation: generation)
        scheduled = 0; finished = 0; done = false; first = false; heardNonzero = false
        voiceGain = PCMVoiceGain()
        return true
    }
    func append(id: String, generation: Int, index: Int, data: Data) {
        guard id == order.responseID, generation == order.generation, !order.stopped else { return }
        if index >= maximumFrames { return } // Never cut off queued audio early merely because the server sent ahead.
        guard data.count == 4800 else { interrupt(reason: "gap"); return }
        for (index, data) in order.append(id: id, generation: generation, index: index, pcm: data) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2400),
                  let channel = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = 2400
            var samples = [Float](repeating: 0, count: 2400)
            data.withUnsafeBytes { bytes in
                for sample in 0..<2400 {
                    let value = Int16(bitPattern: UInt16(bytes[sample * 2]) | (UInt16(bytes[sample * 2 + 1]) << 8))
                    samples[sample] = Float(value) / 32768
                    if value != 0 { heardNonzero = true }
                }
            }
            let boosted = voiceGain.process(samples)
            var energy: Double = 0
            for sample in 0..<2400 {
                channel[sample] = boosted[sample]
                energy += Double(boosted[sample] * boosted[sample])
            }
            let level = min(1, sqrt(energy / 2400) * 5)
            scheduled += 1
            let currentID = order.responseID
            let currentGeneration = order.generation
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.order.stopped, self.order.responseID == currentID,
                          self.order.generation == currentGeneration else { return }
                    self.order.played(index); self.finished += 1
                    self.onLevel?(level)
                    self.emit("playback.ack")
                    self.finishIfReady()
                }
            }
            if !first {
                first = true; player.play(); emit("playback.started"); onStarted?()
                onLevel?(level)
                cap = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Double(self?.maximumFrames ?? 250) / 10))
                    guard !Task.isCancelled else { return }; self?.interrupt(reason: "cap")
                }
            }
        }
        gap?.cancel()
        if order.hasGap {
            gap = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }; self?.interrupt(reason: "gap")
            }
        }
    }
    func complete(id: String, generation: Int) {
        guard id == order.responseID, generation == order.generation, !order.stopped else { return }
        done = true; finishIfReady()
    }
    private func finishIfReady() {
        guard done, finished == scheduled, !order.hasGap else { return }
        gap?.cancel(); cap?.cancel(); order.stop(); player.stop()
        onLevel?(0)
        onFinished?(heardNonzero)
    }
    func interrupt(reason: String, notifyServer: Bool = true) {
        let wasActive = !order.stopped
        player.stop(); gap?.cancel(); cap?.cancel()
        onLevel?(0)
        if !order.stopped, notifyServer { emit("playback.interrupted", reason: reason) }
        order.stop()
        if wasActive { onStopped?() }
        if reason == "gap" || reason == "cap" { onInterrupted?(reason) }
    }
    func reset() { interrupt(reason: "stop_phrase"); order = PlaybackOrder(maximumFrames: maximumFrames) }
    private func emit(_ type: String, reason: String? = nil) {
        var payload: [String: JSONValue] = ["response_id": .string(order.responseID),
            "generation": .number(Double(order.generation)), "through_index": .number(Double(order.throughIndex))]
        if let reason { payload["reason"] = .string(reason) }
        onEvent?(type, payload)
    }
}
