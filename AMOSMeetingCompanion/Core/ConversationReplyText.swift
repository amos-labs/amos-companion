import Foundation

enum ConversationReplyText {
    /// Preserve the stored event verbatim; remove only the known private
    /// history marker from the assistant's presentation/fallback speech.
    static func visible(_ text: String) -> String {
        guard let range = text.range(of: "[interrupted:", options: [.caseInsensitive, .backwards]) else { return text }
        let suffix = text[range.lowerBound...].split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        let known = suffix == "[interrupted: they started talking before hearing any of this reply]"
            || suffix == "[interrupted: they started talking over this reply and may not have heard all of it]"
            || suffix.range(of: #"^\[interrupted: they started talking after hearing the first \d+ sentence\(s\); they did not hear the rest\]$"#, options: .regularExpression) != nil
        guard known else { return text }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func formatted(_ text: String, interrupted: Bool = false) -> AttributedString {
        let clean = visible(text)
        var bullets = clean.replacingOccurrences(of: #"(?m)^\s*[-*+]\s+"#, with: "• ", options: .regularExpression)
        if interrupted, (bullets.components(separatedBy: "**").count - 1) % 2 == 1 { bullets += "**" }
        return (try? AttributedString(markdown: bullets,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(bullets)
    }
    static func plainSpeech(_ text: String) -> String {
        String(formatted(text, interrupted: true).characters)
            .replacingOccurrences(of: #"(?m)^•\s*"#, with: "", options: .regularExpression)
    }
}
