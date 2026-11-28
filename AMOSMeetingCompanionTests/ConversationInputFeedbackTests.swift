import XCTest
@testable import AMOSMeetingCompanion

final class ConversationInputFeedbackTests: XCTestCase {
    func testBriefPauseAfterTheDoesNotSendAnUnfinishedQuestion() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.speech(true, at: 0)
        endpoint.transcript(final: false, at: 0.5)
        XCTAssertNil(endpoint.delay(for: "Could you help me with the", at: 0.6))
        endpoint.speech(false, at: 1)
        endpoint.transcript(final: true, at: 1.1)
        XCTAssertGreaterThan(try XCTUnwrap(endpoint.delay(for: "Could you help me with the", at: 1.5)), 1)
        endpoint.speech(true, at: 2)
        XCTAssertNil(endpoint.delay(for: "Could you help me with the proposal", at: 2.1))
        endpoint.transcript(final: true, at: 3)
        endpoint.speech(false, at: 3.1)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Could you help me with the proposal", at: 4.1)), 0, accuracy: 0.001)
    }
    func testLateFinalResultDoesNotRestartTheEntireQuietPeriod() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.speech(true, at: 0); endpoint.speech(false, at: 1)
        endpoint.transcript(final: true, at: 1.8)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "What time is it?", at: 1.8)), 0.3, accuracy: 0.001)
    }
    func testMissingFinalRecognitionStillHasABoundedSubmissionDelay() throws {
        var endpoint = VoiceTurnEndpoint()
        endpoint.transcript(final: false, at: 1)
        XCTAssertEqual(try XCTUnwrap(endpoint.delay(for: "Tell me about AMOS", at: 2.6)), 0, accuracy: 0.001)
    }
    @MainActor func testRecognisedSpeechIsAcknowledgedBeforeTheNetworkReply() {
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "test" })
        model.microphoneActive = true
        XCTAssertEqual(model.word, "Listening")
        model.partial = "Could you help me"
        XCTAssertEqual(model.word, "Hearing you")
        model.state.sending = true
        XCTAssertEqual(model.word, "Hearing you")
        model.partial = ""
        XCTAssertEqual(model.word, "Thinking")
    }
    func testInternalInterruptionNotesAreNotShownOrSpoken() {
        let note = "[Interrupted: they started talking over this reply and may not have heard all of it]"
        let answer = "I can help with **Finance**.\n\n\(note)"
        XCTAssertEqual(ConversationReplyText.visible(answer), "I can help with **Finance**.")
        XCTAssertEqual(ConversationReplyText.plainSpeech(answer), "I can help with Finance.")
        for suffix in ["[interrupted: they started talking before hearing any of this reply]",
                       "[interrupted: they started talking after hearing the first 2 sentence(s); they did not hear the rest]"] {
            XCTAssertEqual(ConversationReplyText.visible("An answer.\n\n\(suffix)"), "An answer.")
        }
        XCTAssertEqual(ConversationReplyText.visible("See [invoice 42] and [approval needed]."), "See [invoice 42] and [approval needed].")
    }
    func testMarkdownBulletsAndTruncatedBoldDoNotLeakMarkup() {
        let text = "I can help with:\n\n* **Company Overview**: Current status.\n* **Drafting &"
        let formatted = ConversationReplyText.formatted(text, interrupted: true)
        let shown = String(formatted.characters)
        XCTAssertTrue(shown.contains("• Company Overview: Current status."))
        XCTAssertTrue(shown.hasSuffix("• Drafting &"))
        XCTAssertFalse(shown.contains("**"))
        XCTAssertTrue(formatted.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }
}
