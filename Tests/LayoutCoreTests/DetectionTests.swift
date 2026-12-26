import Foundation
import Testing
@testable import LayoutCore

private let detector = LayoutDetector()

private func firstChange(_ input: String, _ layout: TypingLayout) -> (Int, LayoutCorrection)? {
    var typed = ""
    for key in input {
        typed.append(key)
        if let result = detector.correction(for: typed, layout: layout) { return (typed.count, result) }
    }
    return nil
}

@Test func resourcesLoadAndInvalidRecordsFailClosed() {
    #expect(detector.isReady)
    for data in [Data(), Data([255,255,255,255]), Data([0,0,0,0,3,200,1,65,66])] {
        #expect(Lexicon(data: data).wordCount == 0)
    }
}

@Test func switchBeforeSpaceInBothDirections() throws {
    let a = try #require(firstChange("ghbdtn", .english))
    #expect(a.0 == 3)
    #expect(a.1.replacement == "при")
    #expect(a.1.target == .russian)
    let b = try #require(firstChange("руддщ", .russian))
    #expect(b.0 == 4)
    #expect(b.1.replacement == "hell")
    #expect(b.1.target == .english)
}

@Test func typingUnfinishedWordsNotJustDictionaryMatches() throws {
    let examples = ["Привет", "Здравствуйте", "добро", "мир", "хочу", "спасибо", "дела", "когда",
                    "Россия", "любой", "это", "тест", "пример", "можно", "давайте", "пожалуйста",
                    "Hello", "keyboard", "world", "how", "good", "thanks", "meeting", "Apple", "english"]
    for word in examples {
        let target = try #require(KeyboardMapping.layout(of: word))
        let keys = KeyboardMapping.convert(word, from: target)
        let change = try #require(firstChange(keys, target.opposite), "Missed \(word) from \(keys)")
        #expect(change.0 <= 4, "Late switch for \(word)")
        #expect(change.1.replacement == String(word.prefix(change.0)))
        #expect(change.1.target == target)
    }
}

@Test func leaveValidAndAmbiguousPrefixesAlone() throws {
    for word in ["her", "рук", "мы", "vs", "руд", "привет", "как", "день", "hello", "github", "git",
                 "apple", "swift", "json", "npm", "HTTP", "сервер", "тест", "английский", "мир"] {
        let layout = try #require(KeyboardMapping.layout(of: word))
        #expect(firstChange(word, layout) == nil, "Unexpected change in \(word)")
    }
}

@Test func rejectMixedTokensAndPreserveCaps() {
    for token in ["", "hi", "ghB", "GHБ", "e-mail", "a@b", "ghbdtn.", "123", "ghb1", "gh_bd", "a.b/c", "⏎"] {
        #expect(detector.correction(for: token, layout: .english) == nil, "Changed \(token)")
    }
    #expect(detector.correction(for: "GHBDTN", layout: .english)?.replacement == "ПРИВЕТ")
    #expect(detector.correction(for: "руддщ", layout: .english) == nil)
}
