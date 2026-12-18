import XCTest
import AVFoundation
@testable import AMOSMeetingCompanion

final class ConversationAudioDeliveryTests: XCTestCase {
    func testWrittenCompletionWaitsForExpectedLiveVoiceInsteadOfDuplicatingSynthesis() {
        var recovery = ConversationVoiceRecovery()
        XCTAssertEqual(recovery.textFinished("reply", liveExpected: true), .wait)
        XCTAssertEqual(recovery.waitingID, "reply")
        recovery.heard("reply")
        XCTAssertEqual(recovery.liveFinished("reply"), .none)
        XCTAssertEqual(recovery.waitExpired("reply"), .none)
        XCTAssertNil(recovery.waitingID)
    }
    func testSilentLiveCompletionAllowsExactlyOneFallbackAfterTextCompletion() {
        for audioFirst in [false, true] {
            var recovery = ConversationVoiceRecovery()
            if audioFirst {
                XCTAssertEqual(recovery.liveFinished("reply"), .none)
                XCTAssertEqual(recovery.textFinished("reply", liveExpected: true), .fetch)
            } else {
                XCTAssertEqual(recovery.textFinished("reply", liveExpected: true), .wait)
                XCTAssertEqual(recovery.liveFinished("reply"), .fetch)
            }
            XCTAssertEqual(recovery.liveFinished("reply"), .none)
            XCTAssertEqual(recovery.waitExpired("reply"), .none)
        }
    }
    func testCancelledWaitCannotFetchOrStopANewerReply() {
        var recovery = ConversationVoiceRecovery()
        XCTAssertEqual(recovery.textFinished("old", liveExpected: true), .wait)
        recovery.cancel("old")
        XCTAssertEqual(recovery.textFinished("new", liveExpected: true), .wait)
        XCTAssertEqual(recovery.waitExpired("old"), .none)
        XCTAssertEqual(recovery.liveFinished("old"), .none)
        XCTAssertEqual(recovery.waitingID, "new")
        recovery.heard("old")
        XCTAssertEqual(recovery.waitingID, "new")
    }
    func testLostLiveCompletionHasOneBoundedRecoveryAndNonLiveSessionsRecoverImmediately() {
        var recovery = ConversationVoiceRecovery()
        XCTAssertEqual(recovery.textFinished("queued", liveExpected: true), .wait)
        XCTAssertEqual(recovery.waitExpired("queued"), .fetch)
        XCTAssertEqual(recovery.waitExpired("queued"), .none)
        XCTAssertEqual(recovery.textFinished("non-live", liveExpected: false), .fetch)
        XCTAssertEqual(recovery.textFinished("non-live", liveExpected: false), .none)
    }

    @MainActor func testReplyRestartsOutputAfterMicrophonePauseWithoutReconnect() throws {
        var running = true, starts = 0, frames = 0
        let output = ConversationAudioDelivery(prepare: { capturing in
            if !capturing && !running { running = true; starts += 1 }
        }, enqueue: { _, _, _, _ in
            XCTAssertTrue(running, "A connected socket does not mean the audio engine is running")
            frames += 1; return true
        })
        running = false // Pause releases capture and stops the shared audio engine.
        XCTAssertTrue(try output.deliver(id: "reply", generation: 1, index: 0, bytes: Data(count: 4800), capturing: false))
        XCTAssertTrue(try output.deliver(id: "reply", generation: 1, index: 1, bytes: Data(count: 4800), capturing: false))
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(frames, 2)
    }
    @MainActor func testCaptureIsNotReconfiguredWhenReceivingReplyAudio() throws {
        let output = ConversationAudioDelivery(prepare: { capturing in XCTAssertTrue(capturing) }, enqueue: { _, _, _, _ in true })
        XCTAssertTrue(try output.deliver(id: "reply", generation: 1, index: 0, bytes: Data(count: 4800), capturing: true))
    }
    @MainActor func testOutputFailureCannotMarkAnUnplayedFrameAsDelivered() {
        var queued = false
        let output = ConversationAudioDelivery(prepare: { _ in throw APIError(status: 0, code: "output_unavailable") },
            enqueue: { _, _, _, _ in queued = true; return true })
        XCTAssertThrowsError(try output.deliver(id: "reply", generation: 1, index: 0, bytes: Data(count: 4800), capturing: false))
        XCTAssertFalse(queued)
    }
    @MainActor func testNewConversationGenerationDoesNotCancelTheNewServerReply() {
        let engine = AVAudioEngine()
        let player = PlatformPCMPlayer(engine: engine)
        var interruptions = 0
        player.onEvent = { type, _ in if type == "playback.interrupted" { interruptions += 1 } }
        XCTAssertTrue(player.begin(id: "old", generation: 1))
        XCTAssertTrue(player.begin(id: "new", generation: 2, notifyServerOnReplacement: false))
        XCTAssertEqual(interruptions, 0)
        XCTAssertEqual(player.order.responseID, "new")
    }
    @MainActor func testMeetingReplacementKeepsItsExistingInterruptionNotification() {
        let engine = AVAudioEngine()
        let player = PlatformPCMPlayer(engine: engine)
        var interruptions = 0
        player.onEvent = { type, _ in if type == "playback.interrupted" { interruptions += 1 } }
        XCTAssertTrue(player.begin(id: "old", generation: 1))
        XCTAssertTrue(player.begin(id: "new", generation: 2))
        XCTAssertEqual(interruptions, 1)
    }
    @MainActor func testManualStopsEndTheEchoWindowExactlyOnce() {
        for reason in ["stop_phrase", "barge_in", "correction", "gap", "cap"] {
            let engine = AVAudioEngine()
            let player = PlatformPCMPlayer(engine: engine)
            var stopped = 0
            player.onStopped = { stopped += 1 }
            XCTAssertTrue(player.begin(id: "reply", generation: 1))
            player.interrupt(reason: reason)
            player.interrupt(reason: reason)
            XCTAssertEqual(stopped, 1, reason)
        }
    }


    func testLateFramesCannotRaceFallbackOrResurrectAStoppedReply() {
        var recovery = ConversationVoiceRecovery()
        XCTAssertTrue(recovery.acceptsLive("reply"))
        XCTAssertEqual(recovery.textFinished("reply", liveExpected: true), .wait)
        XCTAssertEqual(recovery.liveFinished("reply"), .fetch)
        XCTAssertFalse(recovery.acceptsLive("reply"))
        recovery.outputUnavailable("reply")
        XCTAssertNil(recovery.waitingID)
        XCTAssertTrue(recovery.retryOutput("reply"))
        XCTAssertFalse(recovery.retryOutput("reply"))
        recovery.cancel("reply")
        XCTAssertFalse(recovery.retryOutput("reply"))
        XCTAssertFalse(recovery.acceptsLive("reply"))
        XCTAssertTrue(recovery.acceptsLive("next"))
    }

    func testInterruptedPlaybackOnlyRestartsWhenRequested() {
        var recovery = ConversationVoiceRecovery()
        recovery.heard("partial")
        XCTAssertEqual(recovery.liveFinished("partial"), .none)
        XCTAssertEqual(recovery.textFinished("partial", liveExpected: true), .none)
        XCTAssertFalse(recovery.acceptsLive("partial"))
        XCTAssertNil(recovery.waitingID)
        XCTAssertTrue(recovery.retryOutput("partial"))
        XCTAssertFalse(recovery.retryOutput("partial"))
    }

    @MainActor func testOutputFailureStillConnectsAndFetchesOneSavedReplyWithoutResending() async throws {
        try await checkFailedOutput(silentParts: false)
    }

    @MainActor func testSilentSpeechPartsAdvanceAndReleaseTheMicPrompt() async throws {
        try await checkFailedOutput(silentParts: true)
    }

    @MainActor private func checkFailedOutput(silentParts: Bool) async throws {
        let fixture = ContinuityFixture()
        let session = UUID().uuidString.lowercased(), reply = UUID().uuidString.lowercased()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let api = fixture.client { request in
            if request.url?.path.hasSuffix("/speech") == true {
                if silentParts { return .init(status: 204, data: Data(), headers: ["x-amos-parts": "2"]) }
                return .init(status: 503, data: Data(), delay: 2)
            }
            return .init(data: fixture.json([
                "session_id": session, "mode": "conversation", "voice": true,
                "websocket_path": "/api/v1/companion/sessions/\(session)/events"
            ]))
        }
        let socket = ConversationTestSocket()
        var attempts = 0
        let delivery = ConversationAudioDelivery(prepare: { _ in
            attempts += 1
            throw APIError(status: 0, code: "output_unavailable")
        }, enqueue: { _, _, _, _ in XCTFail("No working output"); return false })
        let model = ConversationModel(api: api, token: { _ in "fixture" }, store: .init(directory: directory),
                                      audioDelivery: delivery, socketFactory: { _ in socket })
        defer {
            model.disconnect()
            ContinuityHTTPRegistry.shared.remove(fixture.host)
            try? FileManager.default.removeItem(at: directory)
        }
        model.configure(company: fixture.account.tenant, user: fixture.account.user)
        let sent = await model.send("Hello")
        XCTAssertTrue(sent)
        XCTAssertTrue(model.connected)
        XCTAssertEqual(attempts, 0)
        func event(_ type: String, _ seq: Int?, _ extra: [String: Any] = [:]) async throws {
            var payload = extra
            payload["response_id"] = reply
            var frame: [String: Any] = ["schema_version": 1, "session_id": session,
                "event_id": UUID().uuidString, "type": type, "payload": payload]
            if let seq { frame["seq"] = seq } else { frame["live"] = true }
            let reader = try XCTUnwrap(socket.reader)
            socket.reader = nil
            reader.resume(returning: fixture.json(frame))
            for _ in 0..<100 where socket.reader == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await event("response.begin", 1)
        try await event("response.text.delta", 2, ["text": "Hello there."])
        for index in 0...3 {
            try await event("response.audio", nil, ["generation": 1, "index": index, "sample_rate": 24000,
                "encoding": "pcm_s16le", "pcm": Data(count: 4800).base64EncodedString()])
        }
        try await event("response.done", 3, ["status": "completed"])
        try await event("response.audio.done", nil, ["generation": 1])
        let requests = { ContinuityHTTPRegistry.shared.requests(fixture.host).filter { $0.url?.path.hasSuffix("/speech") == true } }
        let count = silentParts ? 2 : 1
        for _ in 0..<100 {
            if requests().count == count && (!silentParts || !model.preparingVoice) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(requests().count, count)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.state.messages.last?.text, "Hello there.")
        XCTAssertEqual(model.preparingVoice, !silentParts)
        XCTAssertFalse(model.speaking)
        XCTAssertNil(model.unavailableReplyID)
        model.stopReply()
        XCTAssertFalse(model.preparingVoice)
        XCTAssertEqual(socket.sent.filter { $0["type"]?.string == "message.send" }.count, 1)
    }

    @MainActor func testMicrophoneErrorsOfferTheRightRecoveryAndResetOnDismiss() {
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "" })
        for problem in [RoomAudioError.input, .noAudio, .recognition, .asset] {
            model.microphoneFailed(problem)
            XCTAssertTrue(model.canRetryMicrophone)
            XCTAssertFalse(model.microphoneActive)
        }
        model.microphoneFailed(RoomAudioError.microphone)
        XCTAssertEqual(model.microphoneProblem, .microphone)
        XCTAssertFalse(model.canRetryMicrophone)
        model.error = nil
        XCTAssertNil(model.microphoneProblem)
    }

    func testSpokenCopyLeavesQuotesAndNamesAlone() {
        let text = "[laughs] Haha, AMOS uses the iOS API on GitHub."
        XCTAssertEqual(ConversationReplyText.plainSpeech(text), "Amos uses the eye oh ess A P I on Git Hub.")
        XCTAssertEqual(ConversationReplyText.visible(text), text)
        for original in ["Ha Long Bay", "Haha is a word.", "“Haha!” she said.", "API.example.com", "The word haha is informal."] {
            XCTAssertEqual(ConversationReplyText.plainSpeech(original), original)
        }
    }
}
