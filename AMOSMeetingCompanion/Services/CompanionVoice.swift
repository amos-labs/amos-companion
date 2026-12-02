import Foundation

enum CompanionVoice: String, CaseIterable, Identifiable {
    case british = "bm_george"
    case american = "af_bella"

    static let storageKey = "amos.companionVoice"
    static func selected(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: storageKey) ?? "") ?? .british
    }
    var id: String { rawValue }
    var label: String {
        switch self {
        case .british: "George · British"
        case .american: "Bella · American"
        }
    }
    var language: String { self == .british ? "en-GB" : "en-US" }
    var serverSource: String { "AMOS voice · \(label)" }
    var fallbackSource: String { "iPhone voice · fallback" }
}
