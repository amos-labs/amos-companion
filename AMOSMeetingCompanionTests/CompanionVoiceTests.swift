import XCTest
@testable import AMOSMeetingCompanion

final class CompanionVoiceTests: XCTestCase {
    func testEveryReleasedVoiceSurvivesAnAppUpgrade() throws {
        let suite = "voice-upgrade-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (stored, expected) in [("Amos", CompanionVoice.amos), ("Ames", .ames), ("Ryan", .ryan),
                                   ("af_bella", .american), ("bm_george", .british)] {
            defaults.set(stored, forKey: CompanionVoice.storageKey)
            XCTAssertEqual(CompanionVoice.selected(in: defaults), expected)
        }
    }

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
