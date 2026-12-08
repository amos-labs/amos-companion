import AVFoundation

enum SpeechPace: Double, CaseIterable, Identifiable {
    case standard = 1.0
    case brisk = 1.15
    case fast = 1.5

    static let storageKey = "amos.speechPace"
    static func selected(in defaults: UserDefaults = .standard, voice: CompanionVoice? = nil) -> SpeechPace {
        if let saved = SpeechPace(rawValue: defaults.double(forKey: storageKey)) { return saved }
        return (voice ?? CompanionVoice.selected(in: defaults)) == .amos ? .brisk : .standard
    }
    var id: Double { rawValue }
    var label: String {
        switch self {
        case .standard: "Natural · 1×"
        case .brisk: "Brisk · 1.15×"
        case .fast: "Fast · 1.5×"
        }
    }
    var playbackRate: Float { Float(rawValue) }

    @MainActor static func utterance(_ text: String, voice: CompanionVoice = .selected()) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: voice.language)
        // Apple's synthesis rate is not a linear duration multiplier.
        switch selected(voice: voice) {
        case .standard: utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        case .brisk: utterance.rate = 0.55
        case .fast: utterance.rate = 0.65
        }
        return utterance
    }
}
