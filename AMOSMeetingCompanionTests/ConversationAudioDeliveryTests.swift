import XCTest
import AVFoundation
@testable import AMOSMeetingCompanion

final class ConversationAudioDeliveryTests: XCTestCase {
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
