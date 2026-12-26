import Foundation

/// A one-shot, read-only snapshot of the installed agent. The response is
/// limited to application state. No text, names of other apps or history.
@MainActor
enum ServiceStatus {
    private static let request = Notification.Name("com.atnas111.KeyboardTranslator.status")
    private static let response = Notification.Name("com.atnas111.KeyboardTranslator.statusReply")

    static func serve(snapshot: @escaping @MainActor () -> String) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: request, object: nil, queue: .main
        ) { note in
            guard let id = note.object as? String, UUID(uuidString: id) != nil else { return }
            MainActor.assumeIsolated {
                DistributedNotificationCenter.default().postNotificationName(
                    response, object: id, userInfo: ["service": snapshot()], deliverImmediately: true
                )
            }
        }
    }

    static func printSnapshot() -> Bool {
        let center = DistributedNotificationCenter.default()
        let id = UUID().uuidString
        var received = false
        let observation = center.addObserver(forName: response, object: id, queue: .main) { note in
            guard let value = note.userInfo?["service"] as? String else { return }
            MainActor.assumeIsolated {
                print(value)
                received = true
            }
        }
        defer { center.removeObserver(observation) }
        center.postNotificationName(request, object: id, userInfo: nil, deliverImmediately: true)
        let deadline = Date().addingTimeInterval(2)
        while !received && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if !received { print("No response from the menu-bar app.") }
        return received
    }
}
