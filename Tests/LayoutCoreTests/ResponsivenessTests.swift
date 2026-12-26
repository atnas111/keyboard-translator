import Foundation
import LayoutCore
import Testing

/// A repeatable measurement of the decision alone. AX notification latency,
/// editor writes, rendering and macOS input-source changes are separate.
@Test func measureWarmDecisions() {
    let detector = LayoutDetector()
    let inputs: [(String, TypingLayout)] = [
        ("ghb", .english), ("руд", .russian), ("рудд", .russian),
        ("her", .english), ("рук", .russian), ("hello", .english),
        ("rfr", .english), ("цщк", .russian), ("провер", .russian),
        ("github", .english), ("[jx", .english), ("прив", .russian)
    ]
    for (word, layout) in inputs { _ = detector.correction(for: word, layout: layout) }
    var samples: [UInt64] = []
    samples.reserveCapacity(inputs.count * 1_000)
    var fixes = 0
    for _ in 0..<1_000 {
        for (word, layout) in inputs {
            let start = DispatchTime.now().uptimeNanoseconds
            let correction = detector.correction(for: word, layout: layout)
            samples.append(DispatchTime.now().uptimeNanoseconds - start)
            if correction != nil { fixes += 1 }
        }
    }
    #expect(fixes == 5_000)
    samples.sort()
    let median = Double(samples[samples.count / 2]) / 1_000
    let p95 = Double(samples[samples.count * 95 / 100]) / 1_000
    print("Warm detector, \(samples.count) decisions — median \(median) μs, p95 \(p95) μs")
}
