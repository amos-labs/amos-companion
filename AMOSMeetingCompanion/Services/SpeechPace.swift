import AVFoundation

enum SpeechPace: Double, CaseIterable, Identifiable {
    case standard = 1.0
    case brisk = 1.15
    case fast = 1.5

    static let storageKey = "amos.speechPace"
    static func selected(in defaults: UserDefaults = .standard) -> SpeechPace {
        SpeechPace(rawValue: defaults.double(forKey: storageKey)) ?? .brisk
    }
    var id: Double { rawValue }
    var label: String {
        switch self {
        case .standard: "Standard · 1×"
        case .brisk: "Brisk · 1.15×"
        case .fast: "Fast · 1.5×"
        }
    }
    var playbackRate: Float { Float(rawValue) }

    @MainActor static func utterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        // Apple's synthesis rate is not a linear duration multiplier.
        switch selected() {
        case .standard: utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        case .brisk: utterance.rate = 0.55
        case .fast: utterance.rate = 0.65
        }
        return utterance
    }
}
