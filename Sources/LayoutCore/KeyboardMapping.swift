/// The two macOS input sources supported by the first version.
public enum TypingLayout: String, CaseIterable, Sendable {
    case english, russian

    public var opposite: Self { self == .english ? .russian : .english }
}

public enum KeyboardMapping {
    // Corresponding physical positions on Apple's ABC and Russian layouts.
    // In particular, Russian on macOS puts ё on the backslash key.
    private static let english = Array("qwertyuiop[]\\asdfghjkl;'zxcvbnm,." + "QWERTYUIOP{}|ASDFGHJKL:\"ZXCVBNM<>")
    private static let russian = Array("йцукенгшщзхъёфывапролджэячсмитьбю" + "ЙЦУКЕНГШЩЗХЪЁФЫВАПРОЛДЖЭЯЧСМИТЬБЮ")
    private static let toRussian = Dictionary(uniqueKeysWithValues: zip(english, russian))
    private static let toEnglish = Dictionary(uniqueKeysWithValues: zip(russian, english))

    /// Map only the keys corresponding to Russian letters. Preserve unrelated characters.
    public static func convert(_ text: String, from layout: TypingLayout) -> String {
        let map = layout == .english ? toRussian : toEnglish
        return String(text.map { map[$0] ?? $0 })
    }

    /// Explicit conversion bypasses the prediction thresholds. Each mapped
    /// key swaps in either direction, including ABC punctuation keys that
    /// produce Russian letters. Repeating the operation reverses it.
    public static func swapLayouts(_ text: String) -> String {
        String(text.map { toRussian[$0] ?? toEnglish[$0] ?? $0 })
    }

    /// Keep typing in the language of the last converted word, even if the
    /// selected text was typed before a manual input-source change.
    public static func targetLayout(afterSwapping original: String) -> TypingLayout? {
        for key in original.reversed() where key.isLetter {
            if toEnglish[key] != nil { return .english }
            if toRussian[key] != nil { return .russian }
        }
        return original.contains(where: { toRussian[$0] != nil }) ? .russian : nil
    }

    /// All characters must be consistent with a single layout. The token can be a prefix.
    public static func layout(of text: String) -> TypingLayout? {
        guard let first = text.first else { return nil }
        if toRussian[first] != nil && text.allSatisfy({ toRussian[$0] != nil }) { return .english }
        if toEnglish[first] != nil && text.allSatisfy({ toEnglish[$0] != nil }) { return .russian }
        return nil
    }
}
