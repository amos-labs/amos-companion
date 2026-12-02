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

}
