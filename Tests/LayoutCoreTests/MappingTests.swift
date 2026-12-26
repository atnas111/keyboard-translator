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
