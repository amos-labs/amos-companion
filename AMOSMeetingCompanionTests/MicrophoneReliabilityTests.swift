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
