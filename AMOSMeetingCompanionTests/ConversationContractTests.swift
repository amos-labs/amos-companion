import XCTest
@testable import AMOSMeetingCompanion

final class ConversationContractTests: XCTestCase {
    private func event(_ type: String, seq: Int? = 1, live: Bool? = nil, payload: [String: JSONValue] = [:], session: String = "session") -> ConversationEvent {
        .init(schemaVersion: 1, eventID: UUID(), sessionID: session, seq: seq, live: live, type: type, payload: payload)
    }
    func testWorkerDecisionHintPreservesChatAndReplayCursor() {
        var state = ConversationState()
        state.submitted("Keep talking")
        XCTAssertTrue(state.apply(event("worker.decision_changed", seq: nil, live: true), sessionID: "session"))
        XCTAssertFalse(state.apply(event("worker.decision_changed", seq: nil, live: true, session: "other"), sessionID: "session"))
        XCTAssertEqual(state.lastServerSeq, 0)
        XCTAssertEqual(state.messages.last?.text, "Keep talking")
        XCTAssertTrue(state.sending)
    }
    func testOldInterruptedReplyCannotClearANewerQuestionsThinkingState() {
        var state = ConversationState()
        state.submitted("First question")
        _ = state.apply(event("response.begin", payload: ["response_id": .string("old")]), sessionID: "session")
        state.submitted("Follow-up question")
        _ = state.apply(event("response.done", seq: 2, payload: ["response_id": .string("old"), "status": .string("interrupted")]), sessionID: "session")
        XCTAssertTrue(state.sending)
        XCTAssertTrue(state.isBusy, "The new question is still waiting for its response.begin")
        XCTAssertEqual(state.messages.last?.status, "sending")
        _ = state.apply(event("response.begin", seq: 3, payload: ["response_id": .string("new")]), sessionID: "session")
        XCTAssertTrue(state.isBusy)
        XCTAssertFalse(state.sending)
        _ = state.apply(event("response.done", seq: 4, payload: ["response_id": .string("new"), "status": .string("completed")]), sessionID: "session")
        XCTAssertFalse(state.isBusy)
    }
    func testRejectedFollowUpDoesNotLeaveThinkingStuckAfterOldReplyEnds() {
        var state = ConversationState()
        state.submitted("First question")
        _ = state.apply(event("response.begin", payload: ["response_id": .string("old")]), sessionID: "session")
        state.submitted("Follow-up question")
        _ = state.apply(event("session.rejected", seq: 2, payload: ["sentence": .string("Please reconnect.")]), sessionID: "session")
        _ = state.apply(event("response.done", seq: 3, payload: ["response_id": .string("old"), "status": .string("interrupted")]), sessionID: "session")
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(state.messages.last?.status, "not confirmed")
    }
    func testRealLiveAudioEnvelopeDecodesWithoutSequence() throws {
        let bytes = Data(#"{"schema_version":1,"event_id":"7fc1be71-71c9-4e79-8108-8e8e6ac57349","session_id":"session","live":true,"type":"response.audio","payload":{"generation":2,"index":0}}"#.utf8)
        let decoded = try JSONDecoder().decode(ConversationEvent.self, from: bytes)
        var state = ConversationState()
        XCTAssertTrue(state.apply(decoded, sessionID: "session"))
        XCTAssertEqual(state.lastServerSeq, 0)
    }
    func testReplayDoesNotDuplicateTextAndUnknownEventsAdvanceCursor() {
        var state = ConversationState()
        state.submitted("Hello")
        XCTAssertTrue(state.apply(event("response.begin", payload: ["response_id":.string("reply")]), sessionID: "session"))
        let delta = event("response.text.delta", seq: 2, payload: ["response_id":.string("reply"),"text":.string("Hello back.")])
        XCTAssertTrue(state.apply(delta, sessionID: "session"))
        XCTAssertFalse(state.apply(delta, sessionID: "session"))
        XCTAssertTrue(state.apply(event("future.event", seq: 3), sessionID: "session"))
        XCTAssertEqual(state.messages.last?.text, "Hello back.")
        XCTAssertEqual(state.lastServerSeq, 3)
        XCTAssertFalse(state.apply(event("future.event", seq: 5), sessionID: "session"))
        XCTAssertEqual(state.lastServerSeq, 3)
    }
    func testOtherSessionCannotAlterState() {
        var state = ConversationState()
        XCTAssertFalse(state.apply(event("session.ready", session: "other"), sessionID: "session"))
        XCTAssertEqual(state.lastServerSeq, 0)
    }
    func testLateCompletionCannotFinishNewerReply() {
        var state = ConversationState()
        _ = state.apply(event("response.begin", payload: ["response_id":.string("old")]), sessionID: "session")
        _ = state.apply(event("response.begin", seq: 2, payload: ["response_id":.string("new")]), sessionID: "session")
        _ = state.apply(event("response.done", seq: 3, payload: ["response_id":.string("old"),"status":.string("interrupted")]), sessionID: "session")
        XCTAssertEqual(state.activeResponseID, "new")
        XCTAssertTrue(state.isBusy)
    }
    func testRejectionShowsExactSentenceAndMarksUnconfirmedMessage() {
        var state = ConversationState(); state.submitted("A question")
        _ = state.apply(event("session.rejected", payload: ["sentence":.string("Please sign in again with full access.")]), sessionID: "session")
        XCTAssertEqual(state.notice, "Please sign in again with full access.")
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(state.messages.first?.status, "not confirmed")
    }
    func testQuestionsFilesWorkAndApprovalDoNotExecuteLocally() {
        var state = ConversationState()
        let id = UUID().uuidString
        _ = state.apply(event("question.ask", payload: ["question_id":.string(id),"question":.string("Which?"),"options":.array([.string("A"),.string("B")])]), sessionID: "session")
        _ = state.apply(event("approval.request", seq: 2, payload: ["approval_id":.string(id),"sentence":.string("Send this?")]), sessionID: "session")
        _ = state.apply(event("file.created", seq: 3, payload: ["file_id":.string(id),"name":.string("Report.pdf"),"kind":.string("pdf"),"download_path":.string("/api/v1/example")]), sessionID: "session")
        _ = state.apply(event("work.started", seq: 4, payload: ["work_id":.string(id),"title":.string("Review"),"status":.string("running")]), sessionID: "session")
        XCTAssertEqual(state.question?.options, ["A","B"])
        XCTAssertEqual(state.approval?.id, id)
        XCTAssertEqual(state.files.count, 1)
        XCTAssertEqual(state.work.count, 1)
    }
    func testAtomicCheckpointBindsAccountAndIncludesCursorAndDisplay() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(directory: directory)
        let session = ConversationSession(sessionID: UUID().uuidString, mode: "conversation", websocketPath: "/events", speechPath: nil, voice: true)
        var state = ConversationState()
        _ = state.apply(event("session.ready"), sessionID: "session")
        var presentation = PresentationState()
        presentation.receive(type: "display.present", payload: ["display_id":.string(UUID().uuidString),"block":.string("markdown"),"title":.string("Report"),"text":.string("Text")])
        try store.save(.init(host: "https://app.test", company: "a", user: "person", session: session, state: state, presentation: presentation))
        XCTAssertNil(try store.load(host: "https://app.test", company: "b", user: "person"))
        XCTAssertNil(try store.load(host: "https://other.test", company: "a", user: "person"))
        let saved = try XCTUnwrap(store.load(host: "https://app.test", company: "a", user: "person"))
        XCTAssertEqual(saved.state.lastServerSeq, 1)
        XCTAssertEqual(saved.presentation?.card?.title, "Report")
    }
    func testHTMLRequiresSandboxRenderAndAllowsBoundedDocument() {
        var state = PresentationState()
        let payload: [String: JSONValue] = ["display_id":.string(UUID().uuidString),"block":.string("html"),"title":.string("Chart"),"text":.string("<svg></svg>")]
        state.receive(type: "display.present", payload: payload)
        XCTAssertNil(state.card)
        state.receive(type: "display.present", payload: payload.merging(["render":.string("sandboxed_frame")]) { _,new in new })
        XCTAssertEqual(state.card?.block, .html)
    }
    func testApprovalChallengeBindsPersonCompanyDecisionAndExpiry() throws {
        let id = UUID().uuidString, pending = UUID().uuidString
        let now = Date(), expires = now.addingTimeInterval(120)
        let challenge = ApprovalChallenge(challengeID: id,
            message: "AMOS-DESKTOP-APPROVAL-V1\nchallenge_id=\(id)\npending_id=\(pending)\ndecision=approve\ntenant_id=a\nuser_id=u\nnonce=random\nexpires_at=\(Int(expires.timeIntervalSince1970))",
            expiresAt: ISO8601DateFormatter().string(from: expires))
        XCTAssertNoThrow(try challenge.validate(approvalID: pending, approve: true, company: "a", user: "u", now: now))
        XCTAssertThrowsError(try challenge.validate(approvalID: pending, approve: false, company: "a", user: "u", now: now))
        XCTAssertThrowsError(try challenge.validate(approvalID: pending, approve: true, company: "b", user: "u", now: now))
        XCTAssertThrowsError(try challenge.validate(approvalID: pending, approve: true, company: "a", user: "u", now: expires.addingTimeInterval(1)))
    }
    func testConversationPCMHasItsOwnBoundWithoutChangingMeetingLimit() {
        var meeting = PlaybackOrder(), conversation = PlaybackOrder(maximumFrames: 1200)
        _ = meeting.begin(id: "m", generation: 1); _ = conversation.begin(id: "c", generation: 1)
        XCTAssertEqual(meeting.maximumFrames, 250)
        XCTAssertEqual(conversation.maximumFrames, 1200)
        XCTAssertFalse(conversation.begin(id: "old", generation: 0))
    }
}
