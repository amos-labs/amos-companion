import XCTest
@testable import AMOSMeetingCompanion

final class ConversationInputFeedbackTests: XCTestCase {
    @MainActor func testInterruptingMicStartupDuringHistoryCheckDoesNotOpenASession() async {
        let fixture = ContinuityFixture()
        defer { ContinuityHTTPRegistry.shared.remove(fixture.host) }
        let model = ConversationModel(api: fixture.client(), token: { _ in
            XCTFail("A cancelled microphone request should not start a session")
            return "fixture"
        })
        model.configure(company: fixture.account.tenant, user: fixture.account.user)
        let waiting = expectation(description: "Waiting for shared history")
        var completeCheck: CheckedContinuation<Bool, Never>?
        model.beforeInput = {
            await withCheckedContinuation { continuation in
                completeCheck = continuation
                waiting.fulfill()
            }
        }

        let start = Task { await model.toggleMicrophone() }
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertTrue(model.microphoneStarting)
        // Leaving the app while syncing cancels the user's pending microphone request.
        model.handleInterruption()
        completeCheck?.resume(returning: true)
        await start.value

        XCTAssertFalse(model.microphoneStarting)
        XCTAssertFalse(model.microphoneActive)
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(fixture.host).isEmpty)
    }

    @MainActor func testMicExplainsWhyUnsyncedHistoryBlocksStartup() async {
        let fixture = ContinuityFixture()
        let model = ConversationModel(api: PlatformClient(baseURL: fixture.url), token: { _ in "fixture" })
        model.configure(company: fixture.account.tenant, user: fixture.account.user)
        model.connected = true
        model.beforeInput = { false }

        await model.toggleMicrophone()

        XCTAssertFalse(model.microphoneStarting)
        XCTAssertFalse(model.microphoneActive)
        XCTAssertEqual(model.error, "Shared history is still syncing. Try again when it’s ready.")
    }

    @MainActor func testAutomaticSendUsesFinalCorrectionInsteadOfTheEarlierLungGuess() async throws {
        var model: ConversationModel!
        var finalizations = 0
        model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "fixture" },
            finalizeRecognition: { through in
                finalizations += 1
                XCTAssertEqual(through, 1500)
                model.transcribed(.init(text: "What is the longest word?", startMS: 0, endMS: 1500, isFinal: true))
            })
        defer { model.disconnect() }
        model.microphoneActive = true; model.connected = true
        model.transcribed(.init(text: "What is the lungest word?", startMS: 0, endMS: 1500, isFinal: false))
        for _ in 0..<100 {
            if !model.state.messages.isEmpty { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(finalizations, 1)
        XCTAssertEqual(model.state.messages.map(\.text), ["What is the longest word?"])
    }

    @MainActor func testFinalSpeechKeepsLegitimateLungWithoutAReplacementOrExtraWait() async {
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "fixture" },
            finalizeRecognition: { _ in XCTFail("Final speech needs no extra finalization") })
        defer { model.disconnect() }
        model.microphoneActive = true; model.connected = true
        model.transcribed(.init(text: "Tell me about lung anatomy.", startMS: 0, endMS: 1500, isFinal: true))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(model.state.messages.map(\.text), ["Tell me about lung anatomy."])
    }

    @MainActor func testFinalizationTimeoutSubmitsLatestRecognizedTranscript() async {
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "fixture" },
            finalizeRecognition: { _ in throw RoomAudioError.finalization })
        defer { model.disconnect() }
        model.microphoneActive = true; model.connected = true
        model.transcribed(.init(text: "Review this draft", startMS: 0, endMS: 1500, isFinal: false))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertEqual(model.state.messages.map(\.text), ["Review this draft"])
        XCTAssertEqual(model.partial, "")
        XCTAssertNil(model.error)
    }

    @MainActor func testInputFailureDuringFinalizationRetainsDraftForExplicitSend() async {
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "fixture" },
            finalizeRecognition: { _ in throw RoomAudioError.input })
        defer { model.disconnect() }
        model.microphoneActive = true; model.connected = true
        model.transcribed(.init(text: "Review this draft", startMS: 0, endMS: 1500, isFinal: false))
        await model.submitVoiceTurn(finalize: true)
        XCTAssertTrue(model.state.messages.isEmpty)
        XCTAssertEqual(model.partial, "Review this draft")
        XCTAssertNotNil(model.error)
        // The visible Send action remains an explicit acceptance of the words.
        await model.submitVoiceTurn()
        XCTAssertEqual(model.state.messages.map(\.text), ["Review this draft"])
    }

    @MainActor func testPausingDuringFinalizationDoesNotSubmitTheOldDraft() async throws {
        var entered = false
        let model = ConversationModel(api: PlatformClient(baseURL: URL(string: "https://ci.invalid")!), token: { _ in "fixture" },
            finalizeRecognition: { _ in entered = true; try await Task.sleep(for: .seconds(10)) })
        defer { model.disconnect() }
        model.microphoneActive = true; model.connected = true
        model.transcribed(.init(text: "An unfinished draft", startMS: 0, endMS: 1500, isFinal: false))
        let pending = Task { await model.submitVoiceTurn(finalize: true) }
        for _ in 0..<20 {
            if entered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(entered)
        model.pauseMicrophone(); pending.cancel()
        await pending.value
        XCTAssertTrue(model.state.messages.isEmpty)
        XCTAssertNil(model.error)
    }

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
        XCTAssertEqual(model.word, "Checking microphone")
        model.microphoneLevel(0)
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
