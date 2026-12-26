import Foundation

/// A compact summary of every word beginning with the same physical keys.
struct PrefixEvidence {
    var count = 0
    var best: UInt16 = 0
    var exact: UInt16 = 0
}

struct Lexicon {
    static let maxLength = 12
    private var prefixes: [String: PrefixEvidence] = [:]
    private(set) var wordCount = 0

    subscript(_ prefix: String) -> PrefixEvidence? { prefixes[prefix] }

    init(resource: String) {
        // App bundles carry the lexicons directly. SwiftPM clients use Bundle.module.
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        let url = bundle.url(forResource: resource, withExtension: "lexicon")
        self.init(data: url.flatMap { try? Data(contentsOf: $0) } ?? Data())
    }

    /// Reject a malformed dictionary as a whole. A partial list would make
    /// valid prefixes in that language look like typing mistakes.
    init(data: Data) {
        guard data.count >= 4 else { return }
        let bytes = [UInt8](data)
        let credits = bytes.prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard credits <= bytes.count - 4 else { return }
        var offset = 4 + credits
        var entries = [String: PrefixEvidence]()
        entries.reserveCapacity(min(120_000, bytes.count / 6))
        var words = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 3 else { return }
            let length = Int(bytes[offset])
            let score = UInt16(bytes[offset+1]) | (UInt16(bytes[offset+2]) << 8)
            offset += 3
            guard length > 0, offset + length <= bytes.count,
                  let word = String(bytes: bytes[offset..<(offset+length)], encoding: .utf8) else { return }
            offset += length
            words += 1
            var prefix = ""
            for (index, letter) in word.prefix(Self.maxLength).enumerated() {
                prefix.append(letter)
                guard index >= 2 else { continue }
                var evidence = entries[prefix] ?? PrefixEvidence()
                evidence.count += 1
                evidence.best = max(evidence.best, score)
                if prefix == word { evidence.exact = score }
                entries[prefix] = evidence
            }
        }
        prefixes = entries
        wordCount = words
    }
}
