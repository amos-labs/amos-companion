import AVFoundation

struct SpeechPace: Equatable {
    let rawValue: Double
    static let range = 0.75...1.5
    static let standard = SpeechPace(1)
    static let brisk = SpeechPace(1.15)
    static let fast = SpeechPace(1.5)
    private init(_ value: Double) { rawValue = value }
    init?(rawValue: Double) {
        guard Self.range.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    static let storageKey = "amos.speechPace"
    static func selected(in defaults: UserDefaults = .standard, voice: CompanionVoice? = nil) -> SpeechPace {
        if let saved = SpeechPace(rawValue: defaults.double(forKey: storageKey)) { return saved }
        // At native speed the PCM player bypasses the time-stretch unit.
        return .standard
    }
    var playbackRate: Float { Float(rawValue) }

    /// Apply pronunciation to fallback speech only. Match standalone words,
    /// never a path, address or identifier. The visible transcript is unchanged.
    static func phoneticReply(_ text: String) -> NSAttributedString {
        let reply = NSMutableAttributedString(string: text)
        let pattern = #"(?i)(?<![\w@/.-])device(s|['’]s)?(?![\w@/-]|\.\w)"#
        if let words = try? NSRegularExpression(pattern: pattern) {
            let ipa = NSAttributedString.Key(rawValue: AVSpeechSynthesisIPANotationAttribute)
            for match in words.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let pluralOrPossessive = match.range(at: 1).location != NSNotFound
                reply.addAttribute(ipa, value: pluralOrPossessive ? "dɪˈvaɪsɪz" : "dɪˈvaɪs", range: match.range)
            }
        }
        return reply
    }

    @MainActor static func utterance(_ text: String, voice: CompanionVoice = .selected(),
                                     isReply: Bool = false) -> AVSpeechUtterance {
        let utterance = isReply ? AVSpeechUtterance(attributedString: phoneticReply(text)) : AVSpeechUtterance(string: text)
        let installed = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == voice.language && !$0.voiceTraits.contains(.isPersonalVoice) &&
            !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        utterance.voice = installed.first { $0.quality == .premium }
            ?? installed.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: voice.language)
        // Apple's synthesis rate is not a linear duration multiplier.
        let pace = selected(voice: voice).playbackRate
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * pace))
        return utterance
    }
}
