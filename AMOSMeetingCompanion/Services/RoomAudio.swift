import AVFoundation
import Speech
import CoreMedia

struct TranscriptSpan: Sendable {
    let text: String
    let startMS: Int
    let endMS: Int
    let isFinal: Bool
}

enum RoomAudioError: LocalizedError, Equatable {
    case microphone, speechPermission, unsupported, asset, input, finalization
    var errorDescription: String? {
        switch self {
        case .microphone: return "AMOS needs the microphone. You can allow it in Settings."
        case .speechPermission: return "AMOS needs on-device speech recognition. You can allow it in Settings."
        case .unsupported: return "On-device meeting transcription needs a supported iPhone running iOS 26."
        case .asset: return "The on-device speech model did not download. Try again."
        case .input: return "AMOS could not start the microphone. Try again."
        case .finalization: return "Speech wasn’t confirmed. Review the transcript before sending."
        }
    }
}

/// Converts on the tap's serial audio callback. Buffers are owned by the analyzer stream.
private final class AnalyzerInputBridge: @unchecked Sendable {
    let continuation: AsyncStream<AnalyzerInput>.Continuation
    let format: AVAudioFormat
    let converter: AVAudioConverter
    let onLevel: @Sendable (Double) -> Void
    let clock: SpeechInputClock
    private var meterTick = 0
    init?(source: AVAudioFormat, destination: AVAudioFormat,
          continuation: AsyncStream<AnalyzerInput>.Continuation, clock: SpeechInputClock,
          onLevel: @escaping @Sendable (Double) -> Void) {
        guard let converter = AVAudioConverter(from: source, to: destination) else { return nil }
        self.converter = converter; self.format = destination; self.continuation = continuation
        self.onLevel = onLevel
        self.clock = clock
    }
    func feed(_ input: AVAudioPCMBuffer) {
        meterTick += 1
        if meterTick % 3 == 0, let channel = input.floatChannelData?[0], input.frameLength > 0 {
            var energy: Double = 0
            for sample in 0..<Int(input.frameLength) { energy += Double(channel[sample] * channel[sample]) }
            onLevel(min(1, sqrt(energy / Double(input.frameLength)) * 10))
        }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        let inputBox = ConverterInput(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            guard let buffer = inputBox.take() else { status.pointee = .noDataNow; return nil }
            status.pointee = .haveData; return buffer
        }
        if error == nil, status != .error, output.frameLength > 0 {
            let start = clock.advance(frames: Int64(output.frameLength))
            continuation.yield(AnalyzerInput(buffer: output,
                bufferStartTime: CMTime(value: start, timescale: CMTimeScale(clock.sampleRate))))
        }
    }
}

/// AVAudioConverter invokes this block synchronously, with one input buffer per conversion.
/// The lock also makes the single-consumption contract explicit to Swift concurrency.
private final class ConverterInput: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        lock.lock(); defer { lock.unlock() }
        let result = buffer; buffer = nil; return result
    }
}

/// Real on-device transcription. No microphone audio is written to disk or sent to the backend.
@MainActor
final class RoomAudio {
    let engine = AVAudioEngine()
    var onTranscript: ((TranscriptSpan) -> Void)?
    var onVoiceActivity: ((Bool) -> Void)?
    var onFailure: ((Error) -> Void)?
    var onLevel: ((Double) -> Void)?
    private(set) var echoCancelled = false
    private(set) var capturing = false
    private(set) var termsApplied = false
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var detector: SpeechDetector?
    private var analyzerFormat: AVAudioFormat?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var hasTap = false
    private var epoch = UUID()
    private var inputClock: SpeechInputClock?
    private var echoGuard = PlaybackEchoGuard()
    private var finalizedTranscriptThroughMS = -1

    func beginSpeechOutput(text: String) {
        guard let inputClock else { return }
        echoGuard.begin(at: inputClock.milliseconds, text: text)
    }
    func updateSpeechOutput(text: String) { echoGuard.update(text: text) }
    func endSpeechOutput() {
        if let inputClock { echoGuard.end(at: inputClock.milliseconds) }
    }

    func startPlaybackOnlyIfNeeded(microphoneActive: Bool) throws {
        if !microphoneActive { try startPlaybackOnly() }
    }
    func startPlaybackOnly() throws {
        if engine.isRunning { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        engine.prepare(); try engine.start()
    }

    func prepare() async throws {
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard microphone else { throw RoomAudioError.microphone }
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { throw RoomAudioError.speechPermission }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw RoomAudioError.unsupported
        }
        var preset = SpeechTranscriber.Preset.timeIndexedProgressiveTranscription
        // Keep live captions and capture timestamps, but allow the larger
        // recognition context instead of Apple's lower-accuracy fast mode.
        preset.reportingOptions.remove(.fastResults)
        let transcriber = SpeechTranscriber(locale: locale, preset: preset)
        let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
        let modules: [any SpeechModule] = [transcriber, detector]
        do {
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try await installation.downloadAndInstall()
            }
        } catch { throw RoomAudioError.asset }
        try Task.checkCancellation()
        if engine.isRunning && !capturing {
            if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
            engine.stop()
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        if session.isEchoCancelledInputAvailable { try session.setPrefersEchoCancelledInput(true) }
        try session.setActive(true)
        echoCancelled = session.isEchoCancelledInputEnabled
        let native = engine.inputNode.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: native) else {
            throw RoomAudioError.input
        }
        let analyzer = SpeechAnalyzer(modules: modules)
        try await analyzer.prepareToAnalyze(in: format)
        self.transcriber = transcriber; self.detector = detector
        self.analyzer = analyzer; self.analyzerFormat = format
    }

    func setTerms(_ terms: [String]) async {
        termsApplied = false
        guard !terms.isEmpty, let analyzer else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = Array(terms.prefix(200))
        do { try await analyzer.setContext(context); termsApplied = true } catch { }
    }

    /// Publish final recognition without ending continuous capture. A result
    /// stream can be consumed after finalize returns, so wait for its delivery.
    func finalizeTranscript(through endMS: Int) async throws {
        guard capturing, let analyzer, let clock = inputClock else { throw RoomAudioError.input }
        let currentEpoch = epoch
        try await analyzer.finalize(through: CMTime(value: Int64(clock.milliseconds), timescale: 1000))
        for _ in 0..<60 {
            try Task.checkCancellation()
            guard epoch == currentEpoch, capturing else { throw CancellationError() }
            if finalizedTranscriptThroughMS >= endMS { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw RoomAudioError.finalization
    }

    func startCapture() throws {
        guard !capturing, let analyzer, let transcriber, let detector, let analyzerFormat else { throw RoomAudioError.input }
        let currentEpoch = UUID(); epoch = currentEpoch
        let clock = SpeechInputClock(sampleRate: Int64(analyzerFormat.sampleRate))
        inputClock = clock; echoGuard = PlaybackEchoGuard()
        finalizedTranscriptThroughMS = -1
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(100))
        self.continuation = continuation
        let native = engine.inputNode.outputFormat(forBus: 0)
        guard let bridge = AnalyzerInputBridge(source: native, destination: analyzerFormat, continuation: continuation, clock: clock,
            onLevel: { [weak self] level in
                Task { @MainActor in
                    guard let self, self.epoch == currentEpoch else { return }
                    self.onLevel?(level)
                }
            }) else {
            throw RoomAudioError.input
        }
        tasks.append(Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                    guard result.range.start.seconds.isFinite, CMTimeRangeGetEnd(result.range).seconds.isFinite else { continue }
                    let span = TranscriptSpan(text: String(result.text.characters),
                        startMS: max(0, Int(result.range.start.seconds * 1000)),
                        endMS: max(0, Int(CMTimeRangeGetEnd(result.range).seconds * 1000)), isFinal: result.isFinal)
                    defer {
                        if result.isFinal {
                            self.finalizedTranscriptThroughMS = max(self.finalizedTranscriptThroughMS, span.endMS)
                        }
                        let time = result.resultsFinalizationTime.seconds
                        if time.isFinite, time >= 0 {
                            self.finalizedTranscriptThroughMS = max(self.finalizedTranscriptThroughMS,
                                Int(min(time * 1000, Double(clock.milliseconds))))
                        }
                    }
                    let explicit = Addressing.isWakePhrase(span.text) || CompanionModel.isStop(span.text)
                    guard self.echoGuard.accepts(start: span.startMS, end: span.endMS, text: span.text,
                        echoCancelled: self.echoCancelled, explicitlyAddressed: explicit) else { continue }
                    self.onTranscript?(span)
                }
            } catch { if !Task.isCancelled, self?.epoch == currentEpoch { self?.onFailure?(error) } }
        })
        tasks.append(Task { [weak self] in
            do {
                for try await result in detector.results {
                    guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                    self.onVoiceActivity?(result.speechDetected)
                }
            } catch { if !Task.isCancelled, self?.epoch == currentEpoch { self?.onFailure?(error) } }
        })
        tasks.append(Task { [weak self] in
            do { try await analyzer.start(inputSequence: stream) }
            catch { if !Task.isCancelled, self?.epoch == currentEpoch { self?.onFailure?(error) } }
        })
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: native) { buffer, _ in bridge.feed(buffer) }
        hasTap = true
        do {
            engine.prepare(); try engine.start(); capturing = true
        } catch { stop(); throw error }
    }

    func stop() {
        epoch = UUID()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        capturing = false
        onLevel?(0)
        engine.stop()
        continuation?.finish(); continuation = nil
        tasks.forEach { $0.cancel() }; tasks = []
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil; transcriber = nil; detector = nil
        inputClock = nil; echoGuard = PlaybackEchoGuard()
        finalizedTranscriptThroughMS = -1
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
