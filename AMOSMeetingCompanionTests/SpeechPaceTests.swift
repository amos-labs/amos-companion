import XCTest
import AVFoundation
@testable import AMOSMeetingCompanion

final class SpeechPaceTests: XCTestCase {
    func testDeviceStressUsesWholeWordsInLocalRepliesOnly() {
        let text = "📱 Device, DEVICE! Both devices. The device’s battery and this device's case."
        let spoken = SpeechPace.phoneticReply(text)
        let ipa = NSAttributedString.Key(rawValue: AVSpeechSynthesisIPANotationAttribute)
        XCTAssertEqual(spoken.string, text)
        var words: [String] = []
        spoken.enumerateAttribute(ipa, in: NSRange(text.startIndex..., in: text)) { hint, _, _ in
            if let hint = hint as? String { words.append(hint) }
        }
        XCTAssertEqual(words, ["dɪˈvaɪs", "dɪˈvaɪs", "dɪˈvaɪsɪz", "dɪˈvaɪsɪz", "dɪˈvaɪsɪz"])
        let unchanged = "devise, mydevice deviceID DEVICE_KEY device@example.com device.local /device/v1 on-device"
        XCTAssertEqual(SpeechPace.phoneticReply(unchanged), NSAttributedString(string: unchanged))
    }

    func testFreshAndInvalidPreferencesUseTheVoiceDefault() throws {
        let name = "SpeechPaceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(SpeechPace.selected(in: defaults), .standard)
        XCTAssertEqual(SpeechPace.selected(in: defaults, voice: .ryan), .standard)
        defaults.set(100, forKey: SpeechPace.storageKey)
        XCTAssertEqual(SpeechPace.selected(in: defaults), .standard)
        defaults.set(1.5, forKey: SpeechPace.storageKey)
        XCTAssertEqual(SpeechPace.selected(in: defaults), .fast)
    }

    func testStoredBriskIsRespectedForOtherVoices() throws {
        let name = "SpeechPaceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1.15, forKey: SpeechPace.storageKey)
        XCTAssertEqual(SpeechPace.selected(in: defaults, voice: .ryan), .brisk)
    }

    func testNativeMigrationPreservesExplicitFastPreference() throws {
        let name = "SpeechPaceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1.5, forKey: SpeechPace.storageKey)
        XCTAssertEqual(SpeechPace.selected(in: defaults), .fast)
    }

    /// Render the real PCM player's graph offline: speed must shorten audio,
    /// while the 440 Hz input keeps its pitch. No speaker/microphone is needed.
    @MainActor func testFasterPCMIsShorterWithoutRaisingPitch() throws {
        let normal = try render(.standard)
        let brisk = try render(.brisk)
        let fast = try render(.fast)
        XCTAssertEqual(brisk.duration / normal.duration, 1 / 1.15, accuracy: 0.06)
        XCTAssertEqual(fast.duration / normal.duration, 2.0 / 3.0, accuracy: 0.06)
        XCTAssertEqual(normal.frequency, 440, accuracy: 12)
        XCTAssertEqual(brisk.frequency, normal.frequency, accuracy: 12)
        XCTAssertEqual(fast.frequency, normal.frequency, accuracy: 12)
    }

    @MainActor private func render(_ pace: SpeechPace) throws -> (duration: Double, frequency: Double) {
        let engine = AVAudioEngine()
        let playback = PlatformPCMPlayer(engine: engine, pace: pace)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { playback.interrupt(reason: "test", notifyServer: false); engine.stop() }
        XCTAssertTrue(playback.begin(id: "tone", generation: 1))
        for index in 0..<20 {
            var data = Data()
            for sample in 0..<2400 {
                let time = Double(index * 2400 + sample) / 24_000
                let value = Int16(sin(2 * .pi * 440 * time) * 8000)
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            }
            playback.append(id: "tone", generation: 1, index: index, data: data)
        }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var samples: [Float] = []
        for _ in 0..<20 {
            let status = try engine.renderOffline(4096, to: buffer)
            guard status == .success else { XCTFail("Offline render failed: \(status)"); break }
            samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        let first = try XCTUnwrap(samples.firstIndex(where: { abs($0) > 0.02 }))
        let last = try XCTUnwrap(samples.lastIndex(where: { abs($0) > 0.02 }))
        let duration = Double(last - first + 1) / 24_000
        let crossings = (first..<last).filter { samples[$0] <= 0 && samples[$0 + 1] > 0 }.count
        return (duration, Double(crossings) / duration)
    }
}
