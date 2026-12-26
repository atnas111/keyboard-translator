import Testing
import LayoutCore

@Test func physicalKeyExamples() {
    #expect(KeyboardMapping.convert("Ghbdtn", from: .english) == "Привет")
    #expect(KeyboardMapping.convert("Руддщ", from: .russian) == "Hello")
    #expect(KeyboardMapping.convert("vs", from: .english) == "мы")
    #expect(KeyboardMapping.convert("her", from: .english) == "рук")
    #expect(KeyboardMapping.convert("\\;[]',.", from: .english) == "ёжхъэбю")
}

@Test func roundTripEveryLetter() {
    let source = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    for text in [source, source.uppercased()] {
        let keys = KeyboardMapping.convert(text, from: .russian)
        #expect(KeyboardMapping.layout(of: keys) == .english)
        #expect(KeyboardMapping.convert(keys, from: .english) == text)
    }
}

@Test func mixedOrNonTextInputIsNotAWord() {
    for s in ["", "hiПривет", "git2", "my_id", "🐈", "é", "ok ok"] {
        #expect(KeyboardMapping.layout(of: s) == nil)
    }
    #expect(KeyboardMapping.layout(of: "Ъё") == .russian)
    #expect(KeyboardMapping.layout(of: "[") == .english)
}

@Test func manualSwapWorksInBothDirectionsAndPreservesUnmappedText() {
    #expect(KeyboardMapping.swapLayouts("Ghbdtn! Руддщ! 123 🦊") == "Привет! Hello! 123 🦊")
    #expect(KeyboardMapping.swapLayouts("ghbdtn vbh\nруддщ цщкдв") == "привет мир\nhello world")
    #expect(KeyboardMapping.swapLayouts("her рук") == "рук her")
    #expect(KeyboardMapping.swapLayouts("lf") == "да")
    #expect(KeyboardMapping.swapLayouts("") == "")
    let mixed = "ёЁъЪхХжЖэЭбБюЮ /\nGhbdtn, 👩🏽‍💻! Руддщ? 123"
    #expect(KeyboardMapping.swapLayouts(KeyboardMapping.swapLayouts(mixed)) == mixed)
}

@Test func manualActionMatchesTheLastConvertedWord() {
    #expect(KeyboardMapping.targetLayout(afterSwapping: "Ghbdtn Руддщ! 123") == .english)
    #expect(KeyboardMapping.targetLayout(afterSwapping: "Ghbdtn vbh\n") == .russian)
    #expect(KeyboardMapping.targetLayout(afterSwapping: "люблю") == .english)
    #expect(KeyboardMapping.targetLayout(afterSwapping: "    123 🤝") == nil)
}
