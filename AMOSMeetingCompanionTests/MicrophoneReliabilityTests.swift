import AVFoundation
import Speech
import XCTest
@testable import AMOSMeetingCompanion

final class MicrophoneReliabilityTests: XCTestCase {
    func testRouteAndEngineShareOneRetryWithTheWatchdog() {
        var startup = MicrophoneStartup()
        XCTAssertTrue(startup.takeRetry(position: 0))
        XCTAssertFalse(startup.takeRetry(position: 0))
        var progress = MicrophoneAudioProgress(allowStartupRetry: startup.available)
        XCTAssertEqual(progress.check(position: 0), .wait)
        XCTAssertEqual(progress.check(position: 0), .wait)
        XCTAssertEqual(progress.check(position: 0), .fail)
        var secureReview = MicrophoneStartup(allowed: false)
        XCTAssertFalse(secureReview.takeRetry(position: 0))
        var running = MicrophoneStartup()
        XCTAssertFalse(running.takeRetry(position: 1))
    }

    func testNextBufferCanRearmTheMicOnBuiltInAndHeadsetRoutes() throws {
        for rate in [8_000.0, 16_000, 44_100, 48_000] {
            let frames = AnalyzerInputBridge.tapFrames(for: rate)
            XCTAssertEqual(Double(frames) / rate, 0.04, accuracy: 0.0001)
            let input = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let output = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                     channels: 1, interleaved: true))
            let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream()
            let meter = expectation(description: "Level for every accepted input buffer at \(rate) Hz")
            meter.expectedFulfillmentCount = 9
            let clock = SpeechInputClock(sampleRate: 16_000)
            let bridge = try XCTUnwrap(AnalyzerInputBridge(
                source: input, destination: output, continuation: sink, clock: clock,
                onLevel: { _ in meter.fulfill() }, onFailure: { XCTFail("Input conversion failed") }
            ))
            withExtendedLifetime(stream) {
                for _ in 0..<9 {
                    let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames)!
                    buffer.frameLength = frames
                    buffer.floatChannelData![0].initialize(repeating: 0, count: Int(frames))
                    bridge.feed(buffer)
                }
                sink.finish()
            }
            wait(for: [meter], timeout: 0.2)
            XCTAssertGreaterThan(clock.milliseconds, 330)
        }
    }

    func testTranscriptionHintNeedsSustainedSoundAndOneContinuousPause() {
        var pause = MicrophonePause()
        for ms in stride(from: 0, through: 1600, by: 40) {
            XCTAssertFalse(pause.observe(level: ms == 400 ? 1 : 0, through: ms), "A tap is not speech")
        }
        for ms in stride(from: 1640, through: 4000, by: 40) {
            let level = ms < 2000 || (2600...2960).contains(ms) ? 0.04 : 0
            XCTAssertFalse(pause.observe(level: level, through: ms))
        }
        XCTAssertFalse(pause.observe(level: 0, through: 4000))
        XCTAssertTrue(pause.observe(level: 0, through: 4040))
        XCTAssertTrue(pause.recentlyQuiet)
        XCTAssertTrue(pause.waitingForWords(after: 2000))
        XCTAssertFalse(pause.waitingForWords(after: 2960))
        for ms in stride(from: 4080, through: 6000, by: 40) {
            XCTAssertFalse(pause.observe(level: 0, through: ms))
        }
        XCTAssertFalse(pause.recentlyQuiet)
        XCTAssertFalse(pause.waitingForWords(after: 2000))
        for ms in stride(from: 6040, through: 6600, by: 40) {
            XCTAssertFalse(pause.observe(level: 0.3, through: ms))
        }
        XCTAssertFalse(pause.observe(level: 0, through: 8800), "Missing audio is not a pause")
    }

    func testSteadyFanNoiseDoesNotDelayAQuietFollowUp() throws {
        var input = MicrophonePause()
        var hints: [Int] = []
        for time in stride(from: 0, through: 3400, by: 40) {
            let vent = time % 80 == 0 ? 0.036 : 0.041
            let level = (1400...2160).contains(time) ? 0.12 : vent
            if input.observe(level: level, through: time) { hints.append(time) }
        }
        XCTAssertEqual(hints.filter { $0 > 2160 }, [3240])
        XCTAssertTrue(input.recentlyQuiet)
        XCTAssertFalse(input.waitingForWords(after: 2160))
        var endpoint = VoiceTurnEndpoint()
        endpoint.transcript(final: true, at: 3.4, endMS: 2160)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Which device?", at: 3.4,
                                                    conversational: true, input: input)), 0.32, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Approve", at: 3.4,
                                                    input: input)), 1.0, accuracy: 0.001)
        XCTAssertFalse(input.observe(level: 0.25, through: 3440))
        XCTAssertFalse(input.recentlyQuiet, "A new sound must invalidate the old quiet interval")
    }

    @MainActor func testOptionalFlushSharesTheAnalyzerAndDoesNotConsumeLaterWords() async throws {
        let finalizer = SpeechFinalization()
        var flushed = 0
        var through = 0
        finalizer.requestHint(through: 1000) {
            flushed += 1
            try await Task.sleep(for: .milliseconds(45))
            through = 1000
        }
        finalizer.requestHint(through: 1000) { XCTFail("A second flush must not race the first one") }
        try await finalizer.wait(through: 1800, finalizedThrough: { through }) {
            XCTAssertEqual(through, 1000)
            flushed += 1
            through = 1800
        }
        XCTAssertEqual(flushed, 2)
        finalizer.requestHint(through: 2100) { throw RoomAudioError.recognition }
        try await finalizer.wait(through: 2100, finalizedThrough: { through }) { through = 2100 }
        XCTAssertEqual(through, 2100)
    }

    @MainActor func testCompletedHintDoesNotFlushTheSameAudioTwiceWhileResultsCatchUp() async throws {
        let finalizer = SpeechFinalization()
        var through = 0
        finalizer.requestHint(through: 1800) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(75))
                through = 1500
            }
        }
        try await finalizer.wait(through: 1500, finalizedThrough: { through }) {
            XCTFail("Results can arrive after a flush completes")
        }
        XCTAssertEqual(through, 1500)
        finalizer.reset()
        try await finalizer.wait(through: 1600, finalizedThrough: { through }) { through = 1600 }
        XCTAssertEqual(through, 1600)
    }

    func testPartialWordRecoveryRequiresAFinalMalformedContainedFragment() {
        let draft = TranscriptSpan(text: "Can you check?", startMS: 100, endMS: 1800, isFinal: false)
        func revision(_ text: String, end: Int = 1200, final: Bool = true) -> TranscriptSpan {
            VoiceTurnEndpoint.spokenRevision(.init(text: text, startMS: 300, endMS: end, isFinal: final),
                                               in: [100: draft])
        }
        for text in [". you check?", ", you.", "check.."] {
            let result = revision(text)
            XCTAssertEqual(result.text, draft.text)
            XCTAssertEqual(result.startMS, 100)
            XCTAssertEqual(result.endMS, 1200)
            XCTAssertFalse(result.isFinal)
        }
        XCTAssertEqual(revision("You check").text, "You check")
        XCTAssertEqual(revision(". You choose", end: 1800).text, "You choose")
        XCTAssertEqual(revision(". you check?", final: false).text, ". you check?")
        XCTAssertEqual(revision(".5 milligrams").text, ".5 milligrams")
        XCTAssertEqual(revision("Read the long proposal.").text, "Read the long proposal.")
        XCTAssertEqual(revision(". please stop").text, "please stop")
        XCTAssertTrue(revision("Check again.").isFinal)
    }

    func testResumedAudioCanHoldAQuestionWithoutHangingForeverOnBackgroundNoise() throws {
        var input = MicrophonePause()
        var endpoint = VoiceTurnEndpoint()
        endpoint.transcript(final: true, at: 1.1, endMS: 1000)
        for ms in stride(from: 1000, through: 1800, by: 40) {
            _ = input.observe(level: ms < 1550 ? 0 : 0.4, through: ms)
        }
        XCTAssertGreaterThan(try XCTUnwrap(endpoint.delay(for: "Is the device on?", at: 1.8,
                                                        conversational: true, input: input)), 0)
        XCTAssertFalse(input.waitingForWords(after: 1750))
        for ms in stride(from: 1840, through: 5100, by: 40) {
            _ = input.observe(level: 0.4, through: ms)
        }
        XCTAssertEqual(endpoint.delay(for: "Is the device on?", at: 5.1, conversational: true, input: input), 0)
    }

    @MainActor func testCancelledHintCannotFinalizeANewCapture() async throws {
        let finalizer = SpeechFinalization()
        finalizer.requestHint(through: 1000) { XCTFail("A paused recording must discard its queued hint") }
        finalizer.reset()
        var through = 0
        try await finalizer.wait(through: 100, finalizedThrough: { through }) { through = 100 }
        XCTAssertEqual(through, 100)
    }

    func testConversationalTimingSpeedsUpOnlyCompleteQuestions() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.speech(true, at: 0)
        endpoint.transcript(final: true, at: 1, endMS: 1000)
        XCTAssertNil(endpoint.delay(for: "Is my device connected?", at: 5, conversational: true))
        endpoint.speech(false, at: 1.05)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Is my device connected?", at: 1.05,
                                                    conversational: true)), 0.55, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Approve decision", at: 1.05)), 1.0, accuracy: 0.001)
        for phrase in ["Could you", "What if", "Can you check the", "The other one, um…", "Monday or", "Then…"] {
            XCTAssertGreaterThan(try XCTUnwrap(endpoint.delay(for: phrase, at: 2.8, conversational: true)), 0)
        }
        endpoint.speech(true, at: 2.9)
        XCTAssertNil(endpoint.delay(for: "What if I switch devices?", at: 4, conversational: true))
    }

    func testQuietBeforeTheFirstWordsDoesNotShortenAProvisionalTurn() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.speech(false, at: 0)
        endpoint.transcript(final: false, at: 3, endMS: 3000)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Which device", at: 3, conversational: true)), 1.05, accuracy: 0.001)
        endpoint.transcript(final: false, at: 3.9, endMS: 3900)
        XCTAssertGreaterThan(try XCTUnwrap(endpoint.delay(for: "Which device is mine", at: 4.7, conversational: true)), 0)
    }

    func testBuiltInAndHeadsetFormatsKeepContinuousAudioTime() async throws {
        for (rate, channels) in [(48_000.0, 1), (44_100, 2), (16_000, 1), (8_000, 1)] {
            let native = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)))
            let target = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
            let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream()
            let clock = SpeechInputClock(sampleRate: 16_000)
            let bridge = try XCTUnwrap(AnalyzerInputBridge(
                source: native, destination: target, continuation: sink, clock: clock,
                onLevel: { _ in }, onFailure: { XCTFail("Conversion failed for \(rate) Hz") }
            ))
            for _ in 0..<12 {
                let buffer = try makeBuffer(format: native, frames: AVAudioFrameCount(rate / 10))
                bridge.feed(buffer)
            }
            sink.finish()

            var end = CMTime.zero
            var chunks = 0
            for await item in stream {
                let start = try XCTUnwrap(item.bufferStartTime)
                XCTAssertEqual(CMTimeCompare(start, end), 0)
                let buffer = item.buffer
                XCTAssertEqual(buffer.format, target)
                XCTAssertGreaterThan(buffer.frameLength, 0)
                let signal = try XCTUnwrap(buffer.int16ChannelData?[0])
                XCTAssertTrue((0..<Int(buffer.frameLength)).contains { abs(Int(signal[$0])) > 50 })
                end = start + CMTime(value: Int64(buffer.frameLength), timescale: 16_000)
                chunks += 1
            }
            XCTAssertEqual(chunks, 12)
            XCTAssertEqual(end.seconds, 1.2, accuracy: 0.02)
            XCTAssertEqual(Double(clock.milliseconds) / 1000, end.seconds, accuracy: 0.001)
        }
    }

    func testRouteFormatChangeReportsFailureOnlyOnce() throws {
        let expected = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let headset = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let output = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let (_, sink) = AsyncStream<AnalyzerInput>.makeStream()
        let failure = expectation(description: "Audio route format changed")
        failure.assertForOverFulfill = true
        let clock = SpeechInputClock(sampleRate: 16_000)
        let bridge = try XCTUnwrap(AnalyzerInputBridge(
            source: expected, destination: output, continuation: sink, clock: clock,
            onLevel: { _ in XCTFail("Unusable audio must not show that the microphone is working") },
            onFailure: { failure.fulfill() }
        ))
        bridge.feed(try makeBuffer(format: headset, frames: 1600))
        bridge.feed(try makeBuffer(format: headset, frames: 1600))
        wait(for: [failure], timeout: 0.5)
        XCTAssertEqual(clock.milliseconds, 0)
    }

    func testAnOverloadedAnalyzerReportsLostAudioInsteadOfDroppingWordsSilently() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let output = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let failure = expectation(description: "Analyzer queue overflow")
        failure.assertForOverFulfill = true
        let bridge = try XCTUnwrap(AnalyzerInputBridge(
            source: format, destination: output, continuation: sink, clock: SpeechInputClock(sampleRate: 16_000),
            onLevel: { _ in }, onFailure: { failure.fulfill() }
        ))
        let buffer = try makeBuffer(format: format, frames: 1600)
        withExtendedLifetime(stream) {
            for _ in 0..<4 { bridge.feed(buffer) }
        }
        wait(for: [failure], timeout: 0.5)
    }

    func testFloatingPointOutputIsRejectedBeforeReachingSpeechFramework() throws {
        let floating = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let (_, sink) = AsyncStream<AnalyzerInput>.makeStream()
        XCTAssertNil(AnalyzerInputBridge(
            source: floating, destination: floating, continuation: sink, clock: SpeechInputClock(sampleRate: 16_000),
            onLevel: { _ in }, onFailure: { XCTFail("An unsupported format must be rejected before capture starts") }
        ))
    }

    func testCaptureWatchdogDistinguishesSilenceFromAStoppedAudioStream() {
        var progress = MicrophoneAudioProgress()
        // Even a silent buffer contributes samples to the clock.
        for position in 1...10 { XCTAssertEqual(progress.check(position: position * 1000), .wait) }
        XCTAssertEqual(progress.check(position: 10_000), .wait)
        XCTAssertEqual(progress.check(position: 10_000), .wait)
        XCTAssertEqual(progress.check(position: 11_000), .wait)
        XCTAssertEqual(progress.check(position: 11_000), .wait)
        XCTAssertEqual(progress.check(position: 11_000), .wait)
        XCTAssertEqual(progress.check(position: 11_000), .fail)
    }

    func testMissingStartupSamplesGetExactlyOneRestartThenReportFailure() {
        var progress = MicrophoneAudioProgress()
        for expected in [MicrophoneAudioProgress.Action.wait, .wait, .restartInput, .wait, .wait, .fail] {
            XCTAssertEqual(progress.check(position: 0), expected)
        }
        XCTAssertEqual(progress.check(position: 0), .fail)
    }

    func testSamplesAfterStartupRetryKeepListening() {
        var progress = MicrophoneAudioProgress()
        for _ in 0..<3 { _ = progress.check(position: 0) }
        for position in 1...10 { XCTAssertEqual(progress.check(position: position * 1000), .wait) }
    }

    func testWorkerReviewCaptureDoesNotRestartAutomatically() {
        var progress = MicrophoneAudioProgress(allowStartupRetry: false)
        XCTAssertEqual(progress.check(position: 0), .wait)
        XCTAssertEqual(progress.check(position: 0), .wait)
        XCTAssertEqual(progress.check(position: 0), .fail)
    }

    @MainActor func testTwoConnectedConversationsKeepSeparateCaptureAndDelivery() async throws {
        let first = try await connect()
        defer { first.close() }
        let second = try await connect()
        defer { second.close() }

        first.model.microphoneFailed(RoomAudioError.noAudio)
        XCTAssertFalse(first.model.microphoneActive)
        XCTAssertTrue(first.model.canRetryMicrophone)
        XCTAssertTrue(second.model.microphoneActive)
        XCTAssertNil(second.model.error)

        second.model.transcribed(.init(text: "Question from the second tester", startMS: 0, endMS: 1200, isFinal: true))
        await second.model.submitVoiceTurn()
        XCTAssertEqual(texts(second.socket), ["Question from the second tester"])
        XCTAssertTrue(texts(first.socket).isEmpty)

        first.model.error = nil
        XCTAssertFalse(first.model.canRetryMicrophone)
        first.model.microphoneActive = true
        first.model.transcribed(.init(text: "Question after retry", startMS: 0, endMS: 1000, isFinal: true))
        await first.model.submitVoiceTurn()
        XCTAssertEqual(texts(first.socket), ["Question after retry"])
        XCTAssertEqual(texts(second.socket), ["Question from the second tester"])
    }

    @MainActor func testFinalizationReturnsOnTimeEvenWhenAnalyzerDoesNotAndDoesNotOverlapFlushes() async {
        let finalizer = SpeechFinalization()
        var calls = 0
        var completeFlush: CheckedContinuation<Void, Never>?
        let flush: @MainActor () async throws -> Void = {
            calls += 1
            await withCheckedContinuation { completeFlush = $0 }
        }
        let clock = ContinuousClock()
        let started = clock.now
        for _ in 0..<2 {
            do {
                try await finalizer.wait(through: 2000, timeout: .milliseconds(55), finalizedThrough: { 0 }, flush: flush)
                XCTFail("Silent analyzer should time out")
            } catch { XCTAssertEqual(error as? RoomAudioError, .finalization) }
        }
        XCTAssertLessThan(clock.now - started, .seconds(1))
        XCTAssertEqual(calls, 1)
        completeFlush?.resume()
        finalizer.reset()
    }

    @MainActor func testChangingCaptureCancelsPendingFinalization() async {
        let finalizer = SpeechFinalization()
        let started = expectation(description: "Analyzer flushing old audio")
        let task = Task {
            do {
                try await finalizer.wait(through: 1000, finalizedThrough: { 0 }) {
                    started.fulfill()
                    try await Task.sleep(for: .seconds(4))
                }
                XCTFail("Old capture must not complete")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        await fulfillment(of: [started], timeout: 2)
        finalizer.reset()
        await task.value
        do {
            try await finalizer.wait(through: 100, finalizedThrough: { 100 }) {
                XCTFail("Already final speech should not start a flush")
            }
        } catch { XCTFail("Old failure leaked into a new capture: \(error)") }
    }

    func testDictationWithoutDetectorWaitsAfterNewWordsButNotARevision() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.transcript(final: false, at: 1, endMS: 1200)
        endpoint.transcript(final: false, at: 2, endMS: 2200)
        endpoint.transcript(final: true, at: 2.3, endMS: 2200)
        let delay = try XCTUnwrap(endpoint.delay(for: "Review the new proposal", at: 2.3))
        XCTAssertEqual(delay, 0.7, accuracy: 0.01)
    }

    @MainActor func testImmediateFollowUpAfterPlaybackSendsOnceWithoutManualInput() async throws {
        let harness = try await connect { through in XCTAssertEqual(through, 4550) }
        defer { harness.close() }
        let model = harness.model
        model.speaking = true
        model.microphoneLevel(0.5)
        model.speaking = false
        XCTAssertFalse(model.readyToSpeak)
        model.microphoneLevel(0)
        XCTAssertTrue(model.readyToSpeak)
        model.voiceActivity(true)
        model.transcribed(.init(text: "Can you check?", startMS: 1400, endMS: 3300, isFinal: false))
        model.transcribed(.init(text: ". you check?", startMS: 1800, endMS: 2600, isFinal: true))
        model.transcribed(.init(text: "my calendar for Friday?", startMS: 2800, endMS: 4550, isFinal: true))
        XCTAssertEqual(model.partial, "Can you check? my calendar for Friday?")
        XCTAssertTrue(texts(harness.socket).isEmpty)
        model.voiceActivity(false)
        try await waitForSend(harness.socket)
        model.transcribed(.init(text: "my calendar for Friday?", startMS: 2800, endMS: 4550, isFinal: true))
        XCTAssertEqual(texts(harness.socket), ["Can you check? my calendar for Friday?"])
        XCTAssertTrue(model.partial.isEmpty)
    }

    @MainActor func testRecognizerCorrectionSendsOneCompleteRequestOverTheConversationSocket() async throws {
        var model: ConversationModel!
        var finalizations = 0
        let harness = try await connect { through in
            finalizations += 1
            XCTAssertEqual(through, 1200)
            model.transcribed(.init(text: "Read the long proposal.", startMS: 0, endMS: 1200, isFinal: true))
            // This is an older provisional callback arriving after the final one.
            model.transcribed(.init(text: "Read the lung proposal", startMS: 0, endMS: 1200, isFinal: false))
        }
        model = harness.model
        defer { harness.close() }
        model.transcribed(.init(text: "Read the lung proposal", startMS: 0, endMS: 1200, isFinal: false))
        try await waitForSend(harness.socket)
        XCTAssertEqual(finalizations, 1)
        XCTAssertEqual(texts(harness.socket), ["Read the long proposal."])
        XCTAssertEqual(model.partial, "")
    }

    @MainActor func testSpeechResumingDuringFinalizationWaitsAndSendsTheCombinedQuestion() async throws {
        let entered = expectation(description: "The provisional request is finalizing")
        var finish: CheckedContinuation<Void, Never>?
        let harness = try await connect { _ in
            await withCheckedContinuation {
                finish = $0
                entered.fulfill()
            }
        }
        let model = harness.model
        defer { harness.close() }
        model.transcribed(.init(text: "Could you check", startMS: 0, endMS: 1000, isFinal: false))
        let submit = Task { await model.submitVoiceTurn(finalize: true) }
        await fulfillment(of: [entered], timeout: 2)
        model.voiceActivity(true)
        model.transcribed(.init(text: "Could you check the Friday proposal?", startMS: 0, endMS: 2600, isFinal: true))
        finish?.resume()
        await submit.value
        XCTAssertTrue(texts(harness.socket).isEmpty, "Do not send while the user is speaking")
        model.voiceActivity(false)
        try await waitForSend(harness.socket)
        XCTAssertEqual(texts(harness.socket), ["Could you check the Friday proposal?"])
    }

    @MainActor func testBlockedHistoryKeepsWordsAndManualRetrySendsExactlyOnce() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        var checks = 0
        model.beforeInput = { checks += 1; return checks > 1 }
        model.transcribed(.init(text: "Review this draft", startMS: 0, endMS: 1300, isFinal: true))
        await model.submitVoiceTurn()
        XCTAssertEqual(model.partial, "Review this draft")
        model.error = nil
        model.transferBusy = true
        model.transferBusy = false
        model.voiceActivity(false)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(model.microphonePrompt, "Review before sending")
        XCTAssertTrue(texts(harness.socket).isEmpty)
        await model.submitVoiceTurn()
        XCTAssertEqual(texts(harness.socket), ["Review this draft"])
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(model.partial, "")
    }

    @MainActor func testPausingDuringHistoryCheckCannotSendThePreviousTurnAfterRestart() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        let entered = expectation(description: "Waiting for history before sending")
        var finish: CheckedContinuation<Bool, Never>?
        model.beforeInput = {
            await withCheckedContinuation {
                finish = $0
                entered.fulfill()
            }
        }
        model.transcribed(.init(text: "This turn belongs to the previous capture", startMS: 0, endMS: 1000, isFinal: true))
        let submit = Task { await model.submitVoiceTurn() }
        await fulfillment(of: [entered], timeout: 2)
        model.pauseMicrophone()
        model.microphoneActive = true
        finish?.resume(returning: true)
        await submit.value
        XCTAssertTrue(texts(harness.socket).isEmpty)
        XCTAssertEqual(model.partial, "")
    }

    private func makeBuffer(format: AVAudioFormat, frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frames) {
                data[channel][frame] = 0.35 * sin(Float(frame) * 0.12)
            }
        }
        return buffer
    }

    @MainActor func testSpeakNowRequiresFreshInputAtStartAndAfterEachReply() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        XCTAssertEqual(model.microphonePrompt, "Checking microphone")
        model.microphoneLevel(0) // A valid silent buffer counts as working capture.
        XCTAssertEqual(model.microphonePrompt, "Speak now")
        model.transcribed(.init(text: "What is due today?", startMS: 0, endMS: 1200, isFinal: true))
        XCTAssertEqual(model.microphonePrompt, "Hearing you")
        await model.submitVoiceTurn()
        XCTAssertEqual(model.microphonePrompt, "Thinking")
        model.state.sending = false
        model.state.activeResponseID = "reply"
        model.state.messages.append(.init(id: "reply", role: "assistant", text: "The proposal", status: "streaming"))
        XCTAssertEqual(model.microphonePrompt, "Answering…")
        model.speaking = true
        model.state.activeResponseID = nil
        model.microphoneLevel(0.7)
        XCTAssertEqual(model.microphonePrompt, "Speaking")
        model.speaking = false
        XCTAssertFalse(model.readyToSpeak, "Playback levels cannot rearm the cue")
        model.microphoneLevel(0)
        XCTAssertTrue(model.readyToSpeak)
        model.transcribed(.init(text: "And tomorrow?", startMS: 1600, endMS: 2600, isFinal: true))
        await model.submitVoiceTurn()
        XCTAssertEqual(texts(harness.socket), ["What is due today?", "And tomorrow?"])
        model.state.sending = false
        await model.toggleMicrophone()
        XCTAssertEqual(model.microphonePrompt, "Tap to speak")
        model.microphoneLevel(0.8)
        XCTAssertFalse(model.readyToSpeak)
    }

    @MainActor func testNewFinalWordsDuringSyncRestartThePauseEvenWithoutSpeechDetector() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        var checks = 0
        model.beforeInput = {
            checks += 1
            if checks == 1 {
                XCTAssertEqual(model.microphonePrompt, "Sending…")
                model.transcribed(.init(text: "for Friday", startMS: 1100, endMS: 1950, isFinal: true))
            }
            return true
        }
        model.transcribed(.init(text: "Review the proposal", startMS: 0, endMS: 1000, isFinal: true))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertTrue(texts(harness.socket).isEmpty)
        model.transcribed(.init(text: "at noon", startMS: 2000, endMS: 2700, isFinal: true))
        try await waitForSend(harness.socket)
        XCTAssertEqual(texts(harness.socket), ["Review the proposal for Friday at noon"])
    }

    @MainActor func testFileTransferDoesNotStrandAnAutomaticVoiceTurn() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        model.microphoneLevel(0)
        model.transferBusy = true
        XCTAssertFalse(model.readyToSpeak)
        model.transcribed(.init(text: "Summarize the file", startMS: 0, endMS: 1100, isFinal: true))
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertTrue(texts(harness.socket).isEmpty)
        model.transferBusy = false
        try await waitForSend(harness.socket)
        XCTAssertEqual(texts(harness.socket), ["Summarize the file"])
    }

    @MainActor func testEditDuringSyncCancelsAutomaticSendAndReturnsRecognizedWords() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        model.transcribed(.init(text: "Read that proposal", startMS: 0, endMS: 900, isFinal: true))
        model.beforeInput = {
            XCTAssertEqual(model.takeTranscriptForEditing(), "Read that proposal")
            return true
        }
        await model.submitVoiceTurn(finalize: true)
        XCTAssertFalse(model.microphoneActive)
        XCTAssertNil(model.takeTranscriptForEditing())
        XCTAssertTrue(texts(harness.socket).isEmpty)
        model.beforeInput = nil
        let sent = await model.send("Read the proposal")
        XCTAssertTrue(sent)
        XCTAssertEqual(texts(harness.socket), ["Read the proposal"])
    }

    func testFillerWordsAllowTimeToFinishTheQuestion() throws {
        for text in ["Could you, um…", "Please check, uh", "What about erm"] {
            var endpoint = VoiceTurnEndpoint()
            endpoint.transcript(final: true, at: 1, endMS: 1000)
            XCTAssertGreaterThan(try XCTUnwrap(endpoint.delay(for: text, at: 2.5)), 0)
            XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: text, at: 3.3)), 0)
        }
    }

    @MainActor func testPunctuationOnlyFinalCannotReplaceARecognizedFollowUp() async throws {
        var model: ConversationModel!
        let harness = try await connect { _ in
            // Apple's final result can cover a narrower interval than its draft.
            model.transcribed(.init(text: ",...", startMS: 8114, endMS: 9614, isFinal: true))
        }
        model = harness.model
        defer { harness.close() }
        model.transcribed(.init(text: "How long will that take?", startMS: 5664, endMS: 13466, isFinal: false))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(texts(harness.socket), ["How long will that take?"])
        XCTAssertTrue(model.partial.isEmpty)
        model.transcribed(.init(text: "…", startMS: 13467, endMS: 14000, isFinal: true))
        XCTAssertTrue(model.partial.isEmpty)
        model.transcribed(.init(text: "What’s on my calendar tomorrow?", startMS: 14344, endMS: 16384, isFinal: true))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(texts(harness.socket), ["How long will that take?", "What’s on my calendar tomorrow?"])
    }

    @MainActor func testNarrowPunctuationBoundaryKeepsTheNextQuestionSeparate() async throws {
        let harness = try await connect { through in
            XCTAssertEqual(through, 9614, "Do not flush future audio beyond the actual boundary")
        }
        defer { harness.close() }
        let model = harness.model
        model.transcribed(.init(text: "How long will that take?", startMS: 5664, endMS: 13466, isFinal: false))
        model.transcribed(.init(text: ",...", startMS: 8114, endMS: 9614, isFinal: true))
        XCTAssertEqual(model.partial, "How long will that take?")
        try await waitForSend(harness.socket)
        XCTAssertEqual(texts(harness.socket), ["How long will that take?"])
        model.transcribed(.init(text: "What’s on my calendar tomorrow?", startMS: 9614, endMS: 12814, isFinal: true))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(texts(harness.socket), ["How long will that take?", "What’s on my calendar tomorrow?"])
    }

    func testPunctuationTimingNeverPromotesAProvisionalCommandOrInterruptsSpeech() {
        var endpoint = VoiceTurnEndpoint()
        endpoint.speech(true, at: 0)
        var parts = [0: TranscriptSpan(text: "Review this", startMS: 0, endMS: 3000, isFinal: false)]
        XCTAssertFalse(endpoint.applyPunctuationBoundary(.init(text: ".", startMS: 4000, endMS: 4200, isFinal: true), to: &parts, at: 1))
        XCTAssertTrue(endpoint.applyPunctuationBoundary(.init(text: "…", startMS: 1000, endMS: 1800, isFinal: true), to: &parts, at: 2))
        XCTAssertEqual(parts[0]?.isFinal, false)
        XCTAssertEqual(parts[0]?.endMS, 1800)
        XCTAssertNil(endpoint.delay(for: "Review this", at: 4))
    }

    @MainActor func testPunctuationCannotInterruptPlaybackOrStartAnEmptyTurn() async throws {
        let harness = try await connect()
        defer { harness.close() }
        let model = harness.model
        model.speaking = true
        for (i, text) in ["…", ",...", " ?! ", "。", "—", "  "].enumerated() {
            model.transcribed(.init(text: text, startMS: i * 100, endMS: (i + 1) * 100, isFinal: i.isMultiple(of: 2)))
        }
        XCTAssertTrue(model.speaking)
        model.speaking = false
        model.transcribed(.init(text: " … ", startMS: 700, endMS: 800, isFinal: false))
        XCTAssertTrue(model.partial.isEmpty)
        model.transcribed(.init(text: "42", startMS: 900, endMS: 1200, isFinal: true))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(texts(harness.socket), ["42"])
    }

    @MainActor private func connect(_ finalize: (@MainActor (Int) async throws -> Void)? = nil) async throws
        -> (model: ConversationModel, socket: ConversationTestSocket, close: @MainActor () -> Void) {
        let fixture = ContinuityFixture()
        let session = UUID().uuidString.lowercased()
        let api = fixture.client { request in
            guard request.url?.path == "/api/v1/companion/sessions" else { return .init(status: 404, data: Data()) }
            return .init(data: fixture.json([
                "session_id": session, "mode": "conversation",
                "websocket_path": "/api/v1/companion/sessions/\(session)/events"
            ]))
        }
        let socket = ConversationTestSocket()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let model = ConversationModel(api: api, token: { _ in "fixture" }, store: .init(directory: directory),
                                      finalizeRecognition: finalize, socketFactory: { _ in socket })
        model.configure(company: fixture.account.tenant, user: fixture.account.user)
        model.speak = false
        await model.connect()
        XCTAssertTrue(model.connected)
        model.microphoneActive = true
        return (model, socket, {
            model.disconnect()
            ContinuityHTTPRegistry.shared.remove(fixture.host)
            try? FileManager.default.removeItem(at: directory)
        })
    }

    @MainActor private func waitForSend(_ socket: ConversationTestSocket) async throws {
        for _ in 0..<120 {
            if !texts(socket).isEmpty { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Conversation did not send the recognized request")
    }

    @MainActor private func texts(_ socket: ConversationTestSocket) -> [String] {
        socket.sent.compactMap {
            guard $0["type"]?.string == "message.send", case .object(let payload) = $0["payload"] else { return nil }
            return payload["text"]?.string
        }
    }
}
