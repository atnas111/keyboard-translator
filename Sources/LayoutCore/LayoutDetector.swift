public struct LayoutCorrection: Equatable, Sendable {
    public let replacement: String
    public let target: TypingLayout
}

/// Stateless scoring of the current unfinished word. No timers, networking,
/// background training or access to the rest of the document.
public final class LayoutDetector: Sendable {
    private static let english = Lexicon(resource: "English")
    private static let russian = Lexicon(resource: "Russian")
    public let isReady: Bool

    public init() {
        isReady = Self.english.wordCount == 28_001 && Self.russian.wordCount == 59_533
    }

    /// Never change a plausible prefix in the current layout. Only accept
    /// a unique alternative with enough dictionary support to justify editing.
    public func correction(for token: String, layout: TypingLayout) -> LayoutCorrection? {
        guard isReady, (3...Lexicon.maxLength).contains(token.utf16.count),
              KeyboardMapping.layout(of: token) == layout else { return nil }

        let source = token.lowercased()
        let current = layout == .english ? Self.english : Self.russian
        guard current[source] == nil else { return nil }
        if layout == .english {
            // A dot or apostrophe after a complete word is likely punctuation.
            // Exclude known technical prefixes before a URL or identifier unfolds.
            guard !Self.protectedPrefixes.contains(where: { source.hasPrefix($0) }) else { return nil }
            if let symbol = source.firstIndex(where: { !$0.isLetter }),
               symbol != source.startIndex, current[String(source[..<symbol])]?.exact ?? 0 > 0 {
                return nil
            }
        }
        let mapped = KeyboardMapping.convert(token, from: layout)
        let other = layout == .english ? Self.russian : Self.english
        guard let evidence = other[mapped.lowercased()] else { return nil }

        let allCaps = mapped.allSatisfy(\.isUppercase)
        guard mapped.dropFirst().allSatisfy(\.isLowercase) || (allCaps && mapped.count >= 4) else { return nil }
        let strongWord = evidence.exact >= 410
        if mapped.count == 3 {
            guard strongWord || (evidence.count >= 3 && evidence.best >= 420) else { return nil }
        } else {
            guard strongWord || evidence.best >= 380 || evidence.count >= 3 else { return nil }
        }
        return LayoutCorrection(replacement: mapped, target: layout.opposite)
    }

    private static let protectedPrefixes = [
        "www", "http", "ftp", "ssh", "git", "npm", "npx", "sql", "src", "api",
        "url", "css", "html", "json", "xml", "pdf", "www.", "cmd", "sdk", "tcp", "udp"
    ]
}
