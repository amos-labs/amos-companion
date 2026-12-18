import XCTest
@testable import AMOSMeetingCompanion

final class SessionStateTests: XCTestCase {
    func testReplyReturnsToQuietListeningRatherThanPromptingUserTurn() {
        var state = SessionState(capture: .capturing, dialogue: .speaking)
        state.waitForNextRequest()
        XCTAssertEqual(state.word, "Listening")
        XCTAssertEqual(state.detail, "Say “Hey AMOS” or tap to ask.")
        state.address()
        XCTAssertEqual(state.word, "Hearing you")
    }
    func testWakePhraseAcceptsTranscriberPunctuationAndRejectsMidSentence() {
        XCTAssertTrue(Addressing.isWakePhrase("Hey, AMOS, can you help?"))
        XCTAssertTrue(Addressing.isOnlyWakePhrase("Hey, AMOS!"))
        XCTAssertTrue(Addressing.isOnlyWakePhrase("AMOS"))
        XCTAssertFalse(Addressing.isOnlyWakePhrase("Hey AMOS what is next?"))
        XCTAssertFalse(Addressing.isWakePhrase("We said hey AMOS earlier"))
    }
    func testThinkingAcknowledgesWorkWithoutClaimingSpeech() {
        let state = SessionState(capture: .capturing, dialogue: .preparingReply)
        XCTAssertEqual(state.word, "Thinking")
        XCTAssertEqual(state.detail, "Working on your request.")
    }
    func testQuietVoiceBoostAndSilencePreservation() {
        var gain = PCMVoiceGain()
        XCTAssertEqual(gain.process([0.1, -0.1]), [0.2, -0.2])
        XCTAssertEqual(gain.process([0, 0]), [0, 0])
    }
    func testGainRampsAcrossPacketsWithoutClippingOrLosingASample() {
        var gain = PCMVoiceGain()
        let vowel = [Float](repeating: 0.2, count: 2400)
        let before = gain.process(vowel)
        var louder = vowel
        louder[90] = -1
        let during = gain.process(louder)
        let after = gain.process(vowel)
        XCTAssertEqual(during.count, louder.count)
        XCTAssertEqual(before[2399], during[0], accuracy: 0.003)
        XCTAssertEqual(during[90], -0.92, accuracy: 0.0001)
        XCTAssertEqual(during[2399], after[0], accuracy: 0.0001)
        XCTAssertGreaterThan(after[2399], after[0])
        XCTAssertTrue((during + after).allSatisfy { abs($0) <= 0.92 })
    }

    func testVoiceBoostPreservesPeakHeadroomAndRecoversGradually() {
        var gain = PCMVoiceGain()
        let loud = gain.process([1, -1, 0.5])
        XCTAssertLessThanOrEqual(loud.map(abs).max()!, 0.92)
        XCTAssertEqual(loud[0], -loud[1])
        let quieter = gain.process([0.1])
        XCTAssertLessThan(quieter[0], 0.2)
        XCTAssertGreaterThan(quieter[0], 0.09)
    }
    @MainActor func testShortcutWaitsForStartupAndCoalescesRepeatedPresses() {
        let router = MeetingStartRouter()
        var starts = 0
        router.request(); router.request()
        XCTAssertEqual(starts, 0)
        router.connect { starts += 1 }
        XCTAssertEqual(starts, 1)
    }
    @MainActor func testShortcutRunsImmediatelyAfterStartup() {
        let router = MeetingStartRouter()
        var starts = 0
        router.connect { starts += 1 }
        XCTAssertEqual(starts, 0)
        router.request()
        XCTAssertEqual(starts, 1)
    }
    @MainActor func testShortcutWaitsForReplacementModel() {
        let router = MeetingStartRouter()
        var oldStarts = 0
        var newStarts = 0
        router.connect { oldStarts += 1 }
        router.suspend(); router.request()
        XCTAssertEqual(oldStarts, 0)
        router.connect { newStarts += 1 }
        XCTAssertEqual(newStarts, 1)
        router.connect { newStarts += 1 }
        XCTAssertEqual(newStarts, 1)
    }
    func testReadyAfterInitialSocketRetryRestoresListeningAndAddressing() {
        var state = SessionState()
        state.prepare(); state.disconnect()
        XCTAssertEqual(state.word, "Reconnecting")
        state.ready()
        XCTAssertFalse(state.connectionLost)
        XCTAssertEqual(state.word, "Listening")
        state.address()
        XCTAssertEqual(state.word, "Hearing you")
    }
    func testReadyAfterRetryKeepsLocalPause() {
        var state = SessionState()
        state.prepare(); state.pause(); state.disconnect(); state.ready()
        XCTAssertFalse(state.connectionLost)
        XCTAssertEqual(state.capture, .paused)
        XCTAssertEqual(state.word, "Paused")
        state.resume()
        XCTAssertEqual(state.word, "Listening")
    }
    func testReconnectCannotReopenPausedMicrophone() {
        var state = SessionState()
        state.prepare(); state.ready(); state.pause(); state.disconnect()
        XCTAssertEqual(state.word, "Paused")
        state.reconcile(SessionSnapshot(capture: .capturing, dialogue: .speaking, pendingApproval: nil))
        XCTAssertEqual(state.capture, .paused)
        XCTAssertEqual(state.dialogue, .following)
        state.resume()
        XCTAssertEqual(state.word, "Listening")
    }
    func testDisconnectHasPriorityOverDialogue() {
        var state = SessionState(capture: .capturing, dialogue: .speaking)
        state.disconnect()
        XCTAssertEqual(state.word, "Reconnecting")
        state.address()
        XCTAssertEqual(state.word, "Reconnecting")
    }
    func testStaleAndUnrelatedApprovalCannotReplaceVisibleCard() {
        var state = SessionState(capture: .capturing)
        state.requestApproval(Approval(approvalID: "a", scopeVersion: 2, sentence: "Current scope"))
        state.requestApproval(Approval(approvalID: "a", scopeVersion: 1, sentence: "Old scope"))
        state.requestApproval(Approval(approvalID: "b", scopeVersion: 3, sentence: "Unrelated scope"))
        XCTAssertEqual(state.approval?.sentence, "Current scope")
        state.requestApproval(Approval(approvalID: "a", scopeVersion: 3, sentence: "Revised scope"))
        XCTAssertEqual(state.approval?.sentence, "Revised scope")
    }
    func testStaleClearCannotDismissNewApproval() {
        var state = SessionState(capture: .capturing)
        state.requestApproval(Approval(approvalID: "a", scopeVersion: 2, sentence: "Review it"))
        state.clearApproval(id: "a", scopeVersion: 1)
        XCTAssertNotNil(state.approval)
        state.clearApproval(id: "a", scopeVersion: 2)
        XCTAssertNil(state.approval)
    }
    func testSnapshotIsAuthoritativeForApproval() {
        var state = SessionState(capture: .capturing)
        state.requestApproval(Approval(approvalID: "a", scopeVersion: 1, sentence: "Old"))
        let next = Approval(approvalID: "b", scopeVersion: 1, sentence: "Current")
        state.reconcile(SessionSnapshot(capture: .capturing, dialogue: .following, pendingApproval: next))
        XCTAssertEqual(state.approval, next)
    }
    func testOnlyLeadingWakePhraseCounts() {
        XCTAssertTrue(Addressing.isWakePhrase("AMOS, where would you start?"))
        XCTAssertTrue(Addressing.isWakePhrase(" Hey AMOS, help us."))
        XCTAssertFalse(Addressing.isWakePhrase("We should have AMOS in the next meeting too."))
        XCTAssertFalse(Addressing.isWakePhrase("Amospheric conditions"))
    }
    func testEventSequenceDeduplicationAndAcknowledgement() throws {
        var ledger = EventLedger()
        let first = ledger.make(type: "session.start", session: "s", tenant: "t", actor: "u")
        let second = ledger.make(type: "session.pause", session: "s", tenant: "t", actor: "u")
        XCTAssertEqual([first.seq, second.seq], [1, 2])
        XCTAssertTrue(ledger.accept(first, session: "s", tenant: "t"))
        XCTAssertFalse(ledger.accept(first, session: "s", tenant: "t"))
        XCTAssertFalse(ledger.accept(second, session: "s", tenant: "another-company"))
        ledger.acknowledge(through: 1)
        XCTAssertEqual(ledger.pending.map(\.seq), [2])
    }
    func testWireEnvelopeUsesHandoffKeysAndAcceptsFutureEvents() throws {
        var ledger = EventLedger()
        let event = ledger.make(type: "display.present", payload: ["future": .bool(true)],
                                session: "s", tenant: "t", actor: "u")
        let data = try JSONEncoder().encode(event)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["schema_version", "event_id", "session_id", "tenant_id",
                                              "actor_id", "seq", "sent_at", "type", "payload"]))
        XCTAssertEqual(try JSONDecoder().decode(CompanionEvent.self, from: data), event)
    }
}
