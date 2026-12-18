import Foundation

/// At most +6 dB for quiet voice, with peak headroom and slow gain recovery.
struct PCMVoiceGain {
    private var gain: Float = 2
    mutating func process(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return samples }
        let target = min(Float(2), 0.92 / peak)
        let previous = gain
        let ramp: Int
        if target < gain {
            // Look ahead inside this 100 ms frame. Ease down over up to 10 ms
            // and reach the safe gain before any sample could clip.
            let firstPeak = samples.prefix(240).firstIndex { abs($0) * previous > 0.92 }
            ramp = (firstPeak ?? 239) + 1
            gain = target
        } else {
            // A step at every packet boundary can sound like a click on a vowel.
            ramp = samples.count
            gain = min(target, gain + 0.08)
        }
        var result = samples
        for index in result.indices {
            let ratio = min(1, Float(index + 1) / Float(ramp))
            let scale = previous + (gain - previous) * ratio
            result[index] = max(-0.92, min(0.92, samples[index] * scale))
        }
        return result
    }
}

/// Separately tested ordering/generation rules; PCM is never persisted.
struct PlaybackOrder {
    private(set) var responseID = ""
    private(set) var generation = 0
    private(set) var nextIndex = 0
    private(set) var throughIndex = -1
    private(set) var stopped = true
    private(set) var maximumFrames: Int
    init(maximumFrames: Int = 250) { self.maximumFrames = maximumFrames }
    private var waiting: [Int: Data] = [:]
    var hasGap: Bool { !waiting.isEmpty && waiting[nextIndex] == nil }
    mutating func begin(id: String, generation: Int) -> Bool {
        guard generation > self.generation else { return false }
        let limit = maximumFrames
        self = PlaybackOrder(maximumFrames: limit)
        responseID = id; self.generation = generation; stopped = false
        return true
    }
    mutating func append(id: String, generation: Int, index: Int, pcm: Data) -> [(Int, Data)] {
        guard !stopped, id == responseID, generation == self.generation,
              index >= nextIndex, index < maximumFrames, pcm.count == 4800 else { return [] }
        waiting[index] = pcm
        var ready: [(Int, Data)] = []
        while let next = waiting.removeValue(forKey: nextIndex) {
            ready.append((nextIndex, next)); nextIndex += 1
        }
        return ready
    }
    mutating func played(_ index: Int) { throughIndex = max(throughIndex, index) }
    mutating func stop() { stopped = true; waiting = [:] }
}
