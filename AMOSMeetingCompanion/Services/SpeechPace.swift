import AVFoundation

enum SpeechPace: Double, CaseIterable, Identifiable {
    case standard = 1.0
    case brisk = 1.15
    case fast = 1.5

    static let storageKey = "amos.speechPace"
    static let nativeProfileKey = "amos.nativeSpeechPaceMigrated"
    static func selected(in defaults: UserDefaults = .standard) -> SpeechPace {
        if !defaults.bool(forKey: nativeProfileKey) {
            // Older builds supplied Brisk automatically. The native voice now
            // controls its own pace; retain the explicit Fast option and let
            // users select additional acceleration again after this migration.
            let previous = SpeechPace(rawValue: defaults.double(forKey: storageKey))
            if previous != .fast { defaults.set(SpeechPace.standard.rawValue, forKey: storageKey) }
            defaults.set(true, forKey: nativeProfileKey)
        }
        return SpeechPace(rawValue: defaults.double(forKey: storageKey)) ?? .standard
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
        switch selected() {
        case .standard: utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        case .brisk: utterance.rate = 0.55
        case .fast: utterance.rate = 0.65
        }
        return utterance
    }
}
