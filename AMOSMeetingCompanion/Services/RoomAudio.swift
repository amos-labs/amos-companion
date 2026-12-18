import AVFoundation
import Speech
import CoreMedia
import OSLog
import UIKit

struct TranscriptSpan: Sendable {
    let text: String
    let startMS: Int
    let endMS: Int
    let isFinal: Bool

    // A punctuation-only revision can overlap an entire spoken question.
    // Let SpeechAnalyzer advance its clock without treating it as new speech.
    var hasSpokenContent: Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }
}

enum RoomAudioError: LocalizedError, Equatable {
    case microphone, unsupported, asset, input, noAudio, recognition, finalization
    var errorDescription: String? {
        switch self {
        case .microphone: return "AMOS needs the microphone. You can allow it in Settings."
        case .unsupported: return "This iPhone doesn’t have an on-device English speech model that AMOS can use."
        case .asset: return "The on-device speech model did not download. Try again."
        case .input: return "AMOS couldn’t start the current microphone. If a headset is connected, try the iPhone microphone."
        case .noAudio: return "This iPhone stopped sending microphone audio to AMOS. Try the microphone again. If you’re using a headset, try the iPhone’s built-in mic."
        case .recognition: return "On-device speech recognition stopped. Tap the microphone or Resume to try again."
        case .finalization: return "Speech wasn’t confirmed. Review the transcript before sending."
        }
    }
}

/// Converts on the tap's serial audio callback. Buffers are owned by the analyzer stream.
final class AnalyzerInputBridge: @unchecked Sendable {
    let continuation: AsyncStream<AnalyzerInput>.Continuation
    let format: AVAudioFormat
    private let source: AVAudioFormat
    let converter: AVAudioConverter
    let onLevel: @Sendable (Double) -> Void
    let clock: SpeechInputClock
    private let onFailure: @Sendable () -> Void
    private var failed = false

    /// Request roughly 40 ms at the current route's rate. The OS may return
    /// a different buffer size, so always use the delivered frame count.
    static func tapFrames(for sampleRate: Double) -> AVAudioFrameCount {
        AVAudioFrameCount(min(2048, max(256, (sampleRate * 0.04).rounded())))
    }

    init?(source: AVAudioFormat, destination: AVAudioFormat,
          continuation: AsyncStream<AnalyzerInput>.Continuation, clock: SpeechInputClock,
          onLevel: @escaping @Sendable (Double) -> Void, onFailure: @escaping @Sendable () -> Void) {
        // AnalyzerInput on iOS 27 traps if the buffer isn't signed 16-bit PCM.
        guard destination.commonFormat == .pcmFormatInt16,
              let converter = AVAudioConverter(from: source, to: destination) else { return nil }
        self.converter = converter; self.format = destination; self.continuation = continuation
        self.source = source
        self.onLevel = onLevel
        self.onFailure = onFailure
        self.clock = clock
    }
    func feed(_ input: AVAudioPCMBuffer) {
        guard !failed, input.frameLength > 0 else { return }
        guard source.isEqual(input.format) else { fail(); return }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        let inputBox = ConverterInput(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            guard let buffer = inputBox.take() else { status.pointee = .noDataNow; return nil }
            status.pointee = .haveData; return buffer
        }
        guard error == nil, status != .error else { fail(); return }
        guard output.frameLength > 0 else { return }
        let start = clock.advance(frames: Int64(output.frameLength))
        let item = AnalyzerInput(buffer: output,
            bufferStartTime: CMTime(value: start, timescale: CMTimeScale(clock.sampleRate)))
        if case .dropped = continuation.yield(item) { fail(); return }

        // The very next input buffer after playback can rearm the mic.
        // Silence is still evidence that the tap is running.
        var energy: Double = 0
        if let channel = input.floatChannelData?[0] {
            for sample in 0..<Int(input.frameLength) {
                let value = Double(channel[sample * input.stride])
                energy += value * value
            }
        }
        onLevel(min(1, sqrt(energy / Double(input.frameLength)) * 10))
    }

    private func fail() {
        failed = true
        onFailure()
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
    var canPromptRecognition: (() -> Bool)?
    var onFailure: ((Error) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onInputStalled: (() -> Void)?
    private(set) var echoCancelled = false
    private(set) var capturing = false
    private(set) var termsApplied = false
    private var analyzer: SpeechAnalyzer?
    private enum Transcriber {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let value): value
            case .dictation(let value): value
            }
        }
    }

    private let logger = Logger(subsystem: "com.amoslabs.meetingcompanion", category: "microphone")
    private var transcriber: Transcriber?
    private var detector: SpeechDetector?
    private var analyzerFormat: AVAudioFormat?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var hasTap = false
    private var tapID = UUID()
    private var sessionActive = false
    private var preparing = false
    private(set) var requestingPermission = false
    private var epoch = UUID()
    private var inputClock: SpeechInputClock?
    private var echoGuard = PlaybackEchoGuard()
    private var outputEndedAtMS = -1
    private(set) var pause = MicrophonePause()
    private var finalizedTranscriptThroughMS = -1
    private let finalizer = SpeechFinalization()

    func beginSpeechOutput(text: String) {
        guard let inputClock else { return }
        pause = MicrophonePause()
        echoGuard.begin(at: inputClock.milliseconds, text: text)
    }
    func updateSpeechOutput(text: String) { echoGuard.update(text: text) }
    func endSpeechOutput() {
        guard let inputClock else { return }
        pause = MicrophonePause()
        outputEndedAtMS = inputClock.milliseconds
        echoGuard.end(at: outputEndedAtMS)
    }

    // AVAudioPlayer and AVSpeechSynthesizer don't need a running PCM graph.
    // Never replace a capture session (even one still waiting on permission).
    func prepareStandaloneOutput(microphoneActive: Bool) throws {
        if microphoneActive || engine.isRunning { return }
        guard !preparing, analyzer == nil else { throw CancellationError() }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            sessionActive = true
        } catch {
            report(error, stage: "output route")
            throw error
        }
    }

    func startPlaybackOnlyIfNeeded(microphoneActive: Bool) throws {
        if engine.isRunning { return }
        guard !microphoneActive else { throw RoomAudioError.input }
        try prepareStandaloneOutput(microphoneActive: false)
        engine.prepare()
        do { try engine.start() }
        catch {
            report(error, stage: "reply engine")
            stop()
            engine.reset()
            throw error
        }
    }

    private var startup = MicrophoneStartup()

    func prepare(allowStartupRetry: Bool = true) async throws {
        guard !preparing, !capturing, analyzer == nil else { throw RoomAudioError.input }
        let attempt = UUID()
        epoch = attempt
        preparing = true
        defer { if epoch == attempt { preparing = false; requestingPermission = false } }
        do {
            requestingPermission = AVAudioApplication.shared.recordPermission == .undetermined
            let granted = await AVAudioApplication.requestRecordPermission()
            try checkPreparation(attempt)
            guard granted else { throw RoomAudioError.microphone }
            if requestingPermission {
                // The first permission sheet briefly makes the app inactive.
                for _ in 0..<40 {
                    if UIApplication.shared.applicationState != .inactive { break }
                    try await Task.sleep(for: .milliseconds(50))
                    try checkPreparation(attempt)
                }
            }
            requestingPermission = false
            let locale = Locale(identifier: "en-US")
            if SpeechTranscriber.isAvailable,
               let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                var preset = SpeechTranscriber.Preset.timeIndexedProgressiveTranscription
                preset.reportingOptions.remove(.fastResults)
                let primary = SpeechTranscriber(locale: supported, preset: preset)
                do {
                    try await prepareAnalyzer(.speech(primary), attempt: attempt)
                } catch RoomAudioError.asset {
                    try await prepareDictation(locale: locale, attempt: attempt)
                }
            } else {
                try await prepareDictation(locale: locale, attempt: attempt)
            }
            try checkPreparation(attempt)
            startup = MicrophoneStartup(allowed: allowStartupRetry)
            do { try activateCaptureSession() }
            catch RoomAudioError.input {
                guard startup.takeRetry(position: 0) else { throw RoomAudioError.input }
                // Give iOS time to finish switching from playback to record.
                try await Task.sleep(for: .milliseconds(200))
                try checkPreparation(attempt)
                try activateCaptureSession(preferEchoCancellation: false)
            }
        } catch {
            if epoch == attempt { stop() }
            throw error
        }
    }

    private func prepareDictation(locale: Locale, attempt: UUID) async throws {
        try checkPreparation(attempt)
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw RoomAudioError.unsupported
        }
        let module = DictationTranscriber(locale: supported, preset: .progressiveLongDictation)
        try await prepareAnalyzer(.dictation(module), attempt: attempt)
    }

    private func prepareAnalyzer(_ transcriber: Transcriber, attempt: UUID) async throws {
        try checkPreparation(attempt)
        var detector: SpeechDetector?
        if case .speech = transcriber {
            detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
        }
        var modules = [transcriber.module]
        if let detector { modules.append(detector) }
        let analyzer = SpeechAnalyzer(modules: modules)
        do {
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try await installation.downloadAndInstall()
            }
            try checkPreparation(attempt)
            let preferred = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                          channels: 1, interleaved: true)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: preferred),
                  format.commonFormat == .pcmFormatInt16 else {
                throw RoomAudioError.asset
            }
            try checkPreparation(attempt)
            try await analyzer.prepareToAnalyze(in: format)
            try checkPreparation(attempt)
            self.transcriber = transcriber
            self.detector = detector
            self.analyzer = analyzer
            analyzerFormat = format
        } catch {
            await analyzer.cancelAndFinishNow()
            try checkPreparation(attempt)
            report(error, stage: "speech setup")
            throw RoomAudioError.asset
        }
    }

    private func checkPreparation(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard epoch == attempt else { throw CancellationError() }
    }

    private func activateCaptureSession(preferEchoCancellation: Bool = true) throws {
        if engine.isRunning { engine.stop() }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            // Set the optional preference before activating the I/O route.
            // The recovery path asks for regular microphone input.
            if session.isEchoCancelledInputAvailable || session.prefersEchoCancelledInput {
                do { try session.setPrefersEchoCancelledInput(preferEchoCancellation) }
                catch { report(error, stage: "echo cancellation preference") }
            }
            try session.setActive(true)
            sessionActive = true
        } catch {
            report(error, stage: "microphone route")
            throw RoomAudioError.input
        }
        echoCancelled = session.isEchoCancelledInputEnabled
    }

    private func report(_ error: Error, stage: String) {
        let failure = error as NSError
        logger.error("\(stage, privacy: .public) failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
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
        guard capturing, let analyzer else { throw RoomAudioError.input }
        try await finalizer.wait(through: endMS, finalizedThrough: { self.finalizedTranscriptThroughMS }) {
            // Asking for the latest captured timestamp can wait on audio that
            // has not reached the analyzer. Flush what the analyzer consumed.
            try await analyzer.finalize(through: nil)
        }
    }

    func startCapture(allowStartupRetry: Bool = true) throws {
        guard !capturing, let analyzer, let transcriber, let analyzerFormat else { throw RoomAudioError.input }
        let currentEpoch = UUID(); epoch = currentEpoch
        let clock = SpeechInputClock(sampleRate: Int64(analyzerFormat.sampleRate))
        inputClock = clock; echoGuard = PlaybackEchoGuard(); outputEndedAtMS = -1
        pause = MicrophonePause()
        finalizedTranscriptThroughMS = -1
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(100))
        self.continuation = continuation
        tasks.append(Task { [weak self] in
            do {
                switch transcriber {
                case .speech(let module):
                    for try await result in module.results {
                        guard let self, self.epoch == currentEpoch, !Task.isCancelled else { return }
                        self.accept(result, text: String(result.text.characters), clock: clock)
                    }
                case .dictation(let module):
                    for try await result in module.results {
                        guard let self, self.epoch == currentEpoch, !Task.isCancelled else { return }
                        self.accept(result, text: String(result.text.characters), clock: clock)
                    }
                }
                // A result sequence can close without throwing.
                self?.captureFailed(RoomAudioError.recognition, attempt: currentEpoch)
            } catch { self?.captureFailed(error, attempt: currentEpoch) }
        })
        if let detector {
            tasks.append(Task { [weak self] in
                do {
                    for try await result in detector.results {
                        guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                        self.onVoiceActivity?(result.speechDetected)
                    }
                } catch {
                    guard let self, self.epoch == currentEpoch, !Task.isCancelled else { return }
                    self.report(error, stage: "speech detection")
                    self.onVoiceActivity?(false)
                }
            })
        }
        tasks.append(Task { [weak self] in
            do { try await analyzer.start(inputSequence: stream) }
            catch { self?.captureFailed(error, attempt: currentEpoch) }
        })
        do {
            do {
                try startInputEngine(format: analyzerFormat, clock: clock, continuation: continuation)
            } catch {
                report(error, stage: "initial microphone input")
                guard allowStartupRetry, startup.takeRetry(position: clock.milliseconds) else { throw error }
                try restartInputIfSilent(format: analyzerFormat, clock: clock, continuation: continuation)
                guard engine.isRunning else { throw RoomAudioError.input }
            }
            capturing = true
        } catch {
            report(error, stage: "capture engine")
            stop()
            throw RoomAudioError.input
        }

        let canRestart = allowStartupRetry && startup.available
        tasks.append(Task { [weak self] in
            var progress = MicrophoneAudioProgress(allowStartupRetry: canRestart)
            var lastPosition = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.epoch == currentEpoch, self.capturing else { return }
                let position = clock.milliseconds
                if position == lastPosition { self.onInputStalled?() }
                lastPosition = position
                switch progress.check(position: position) {
                case .wait:
                    continue
                case .restartInput:
                    do { try self.restartInputIfSilent(format: analyzerFormat, clock: clock, continuation: continuation) }
                    catch {
                        self.report(error, stage: "restart microphone input")
                        self.onFailure?(RoomAudioError.noAudio)
                        return
                    }
                case .fail:
                    self.report(RoomAudioError.noAudio, stage: "capture progress")
                    self.onFailure?(RoomAudioError.noAudio)
                    return
                }
            }
        })
    }

    private func startInputEngine(format: AVAudioFormat, clock: SpeechInputClock,
                                  continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        let inputNode = engine.inputNode
        let native = inputNode.outputFormat(forBus: 0)
        let currentTap = UUID()
        tapID = currentTap
        guard native.sampleRate > 0, native.channelCount > 0,
              let bridge = AnalyzerInputBridge(source: native, destination: format, continuation: continuation, clock: clock,
                onLevel: { [weak self] level in
                    // A delayed main-actor callback from the speaker interval
                    // must not make "Speak now" appear on a stalled mic.
                    let capturedThrough = clock.milliseconds
                    Task { @MainActor in
                        guard let self, self.tapID == currentTap, self.capturing,
                              capturedThrough > self.outputEndedAtMS else { return }
                        self.onLevel?(level)
                        self.checkForPause(level: level, through: capturedThrough)
                    }
                }, onFailure: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.tapID == currentTap, self.capturing else { return }
                        self.onFailure?(RoomAudioError.input)
                    }
                }) else { throw RoomAudioError.input }

        let frames = AnalyzerInputBridge.tapFrames(for: native.sampleRate)
        inputNode.installTap(onBus: 0, bufferSize: frames, format: nil) { buffer, _ in bridge.feed(buffer) }
        hasTap = true
        engine.prepare()
        try engine.start()
    }

    private func checkForPause(level: Double, through ms: Int) {
        guard canPromptRecognition?() == true else {
            pause = MicrophonePause()
            return
        }
        guard pause.observe(level: level, through: ms),
              let analyzer, finalizedTranscriptThroughMS < ms else { return }
        // Finalize only the quiet interval we observed. Later audio can belong
        // to a different phrase, even if this task runs a little late.
        let boundary = CMTime(value: Int64(ms), timescale: 1000)
        finalizer.requestHint(through: ms) { [weak self] in
            guard let self, self.capturing, self.canPromptRecognition?() == true else { throw CancellationError() }
            try await analyzer.finalize(through: boundary)
        }
    }

    private func restartInputIfSilent(format: AVAudioFormat, clock: SpeechInputClock,
                                      continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        // A first buffer may have arrived since the watchdog last read the clock.
        guard clock.milliseconds == 0 else { return }
        stopInputEngine()
        engine.reset()
        let session = AVAudioSession.sharedInstance()
        if sessionActive {
            try session.setActive(false)
            sessionActive = false
        }
        try activateCaptureSession(preferEchoCancellation: false)
        try startInputEngine(format: format, clock: clock, continuation: continuation)
    }

    private func stopInputEngine() {
        tapID = UUID()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        engine.stop()
    }

    private func accept(_ result: any SpeechModuleResult, text: String, clock: SpeechInputClock) {
        let start = result.range.start.seconds
        let end = CMTimeRangeGetEnd(result.range).seconds
        guard start.isFinite, end.isFinite else { return }
        let span = TranscriptSpan(text: text, startMS: max(0, Int(start * 1000)),
                                  endMS: max(0, Int(end * 1000)), isFinal: result.isFinal)
        defer {
            if span.isFinal { finalizedTranscriptThroughMS = max(finalizedTranscriptThroughMS, span.endMS) }
            let time = result.resultsFinalizationTime.seconds
            if time.isFinite, time >= 0 {
                finalizedTranscriptThroughMS = max(finalizedTranscriptThroughMS,
                    Int(min(time * 1000, Double(clock.milliseconds))))
            }
        }
        let explicit = Addressing.isWakePhrase(text) || CompanionModel.isStop(text)
        guard echoGuard.accepts(start: span.startMS, end: span.endMS, text: text,
                                echoCancelled: echoCancelled, explicitlyAddressed: explicit) else { return }
        onTranscript?(span)
    }

    private func captureFailed(_ error: Error, attempt: UUID) {
        guard epoch == attempt, !Task.isCancelled else { return }
        report(error, stage: "on-device recognition")
        onFailure?(RoomAudioError.recognition)
    }

    func stop() {
        epoch = UUID()
        preparing = false; requestingPermission = false; echoCancelled = false
        capturing = false
        stopInputEngine()
        onLevel?(0)
        continuation?.finish(); continuation = nil
        tasks.forEach { $0.cancel() }; tasks = []
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil; transcriber = nil; detector = nil; analyzerFormat = nil
        inputClock = nil; echoGuard = PlaybackEchoGuard()
        finalizedTranscriptThroughMS = -1
        finalizer.reset()
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
