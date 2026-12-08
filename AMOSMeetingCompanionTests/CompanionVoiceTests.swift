import XCTest
@testable import AMOSMeetingCompanion

final class CompanionVoiceTests: XCTestCase {
    func testPreferenceDefaultsToAmosAndPersistsAmerican() throws {
        XCTAssertEqual(CompanionVoice.allCases, [.amos, .ames, .ryan, .american, .british])
        let suite = "voice-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(CompanionVoice.selected(in: defaults), .amos)
        defaults.set(CompanionVoice.american.rawValue, forKey: CompanionVoice.storageKey)
        XCTAssertEqual(CompanionVoice.selected(in: defaults), .american)
        defaults.set("unknown", forKey: CompanionVoice.storageKey)
        XCTAssertEqual(CompanionVoice.selected(in: defaults), .amos)
    }
}
