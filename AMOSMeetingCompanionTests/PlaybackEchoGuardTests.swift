import XCTest
@testable import AMOSMeetingCompanion

final class PlaybackEchoGuardTests: XCTestCase {
    private let reply = "Hi! I'm ready to help. Would you like to pick one of those starters, or is there something else you'd like to work on?"

    func testDelayedSpeakerTranscriptIsRejectedAfterPlaybackHasEnded() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: reply)
        guarder.end(at: 5000)
        // Delivered later, with Speaking already false; capture time still
        // shows that the phone heard its own reply (the screenshot regression).
        XCTAssertFalse(guarder.accepts(start: 1800, end: 4900,
            text: "Would you like to pick one of those starters, or is there something else you'd like to work on?",
            echoCancelled: false, explicitlyAddressed: false))
        XCTAssertTrue(guarder.accepts(start: 5300, end: 6200, text: "What is eighteen times twenty four?",
            echoCancelled: false, explicitlyAddressed: false))
        // A quick human follow-up must not be swallowed by acoustic ring-out.
        XCTAssertTrue(guarder.accepts(start: 5050, end: 5900, text: "What time is it?",
            echoCancelled: false, explicitlyAddressed: false))
        XCTAssertTrue(guarder.accepts(start: 4950, end: 5900, text: "What time is it?",
            echoCancelled: false, explicitlyAddressed: false))
        XCTAssertFalse(guarder.accepts(start: 5050, end: 5200, text: "work on",
            echoCancelled: false, explicitlyAddressed: false))
    }
    func testEchoCancelledRouteStillRejectsLeakedPrefixAndSuffixButAllowsBargeIn() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: reply)
        for text in ["Would", "Would you like", "something else you'd like to work on"] {
            XCTAssertFalse(guarder.accepts(start: 1500, end: 1900, text: text,
                echoCancelled: true, explicitlyAddressed: false))
        }
        XCTAssertTrue(guarder.accepts(start: 1500, end: 1900, text: "Actually calculate eighteen times twenty four",
            echoCancelled: true, explicitlyAddressed: false))
    }
    func testUncancelledSpeakerKeepsExplicitWakeAndStopAvailable() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: reply)
        XCTAssertFalse(guarder.accepts(start: 1500, end: 1800, text: "a different unaddressed sound",
            echoCancelled: false, explicitlyAddressed: false))
        for text in ["stop", "Hey Amos what time is it"] {
            XCTAssertTrue(guarder.accepts(start: 1500, end: 1800, text: text,
                echoCancelled: false, explicitlyAddressed: true))
        }
    }
    func testActuallyQuotingTheAssistantAfterItFinishesIsAllowed() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: reply); guarder.end(at: 3000)
        XCTAssertTrue(guarder.accepts(start: 3300, end: 4000, text: "Would you like to pick one of those starters",
            echoCancelled: false, explicitlyAddressed: false))
    }
    func testCaptureClockUsesResampledFramesAndFreshCaptureStartsAtZero() {
        let clock = SpeechInputClock(sampleRate: 16_000)
        XCTAssertEqual(clock.advance(frames: 1600), 0)
        XCTAssertEqual(clock.advance(frames: 800), 1600)
        XCTAssertEqual(clock.milliseconds, 150)
        XCTAssertEqual(SpeechInputClock(sampleRate: 24_000).milliseconds, 0)
    }

    func testOneMisrecognizedWordInLeakedOutputDoesNotInterruptTheReply() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: "Please review the long proposal before Friday.")
        XCTAssertFalse(guarder.accepts(start: 1500, end: 2200,
            text: "Please review the lung proposal before Friday",
            echoCancelled: true, explicitlyAddressed: false))
        guarder.end(at: 3000)
        XCTAssertFalse(guarder.accepts(start: 1600, end: 2800,
            text: "Please review the lung proposal before Friday",
            echoCancelled: true, explicitlyAddressed: false))
    }

    func testNearEchoStillAllowsNewQuestionsExplicitAddressingAndLaterQuotation() {
        var guarder = PlaybackEchoGuard()
        guarder.begin(at: 1000, text: "Please review the long proposal before Friday.")
        for text in ["What about the budget", "Actually use the shorter proposal", "lung"] {
            XCTAssertTrue(guarder.accepts(start: 1500, end: 2200, text: text,
                echoCancelled: true, explicitlyAddressed: false))
        }
        XCTAssertTrue(guarder.accepts(start: 1500, end: 2200,
            text: "Hey Amos stop speaking", echoCancelled: true, explicitlyAddressed: true))
        guarder.end(at: 3000)
        XCTAssertTrue(guarder.accepts(start: 3350, end: 4000,
            text: "Please review the lung proposal before Friday",
            echoCancelled: true, explicitlyAddressed: false))
    }
}
