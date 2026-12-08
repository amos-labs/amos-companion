import Foundation

enum CompanionVoice: String, CaseIterable, Identifiable {
    case amos = "Amos"
    case ames = "Ames"
    case ryan = "Ryan"
    case american = "af_bella"
    case british = "bm_george"

    static let storageKey = "amos.companionVoice"
    static func selected(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: storageKey) ?? "") ?? .amos
    }
    var id: String { rawValue }
    var label: String {
        switch self {
        case .amos: "Amos"
        case .ames: "Ames"
        case .ryan: "Ryan"
        case .british: "George · British"
        case .american: "Bella · American"
        }
    }
    var language: String { self == .british ? "en-GB" : "en-US" }
    var serverSource: String { "AMOS voice · \(label)" }
    var fallbackSource: String { "iPhone voice · fallback" }
}
