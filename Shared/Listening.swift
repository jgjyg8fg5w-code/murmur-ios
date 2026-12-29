import ActivityKit
import AppIntents
import SwiftUI

/// What the lock screen and the Dynamic Island show. Used by the app and by its Live Activity.
struct Listening: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var label = ""      // "Answer", "Reminder"
        var text = ""       // the last thing it whispered
    }
    let since: Date
}

/// The Stop button. The system runs this inside the app, which hears the notification.
struct StopListening: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop listening"
    static var isDiscoverable: Bool { false }
    func perform() async throws -> some IntentResult {
        await MainActor.run { NotificationCenter.default.post(name: .stopListening, object: nil) }
        return .result()
    }
}

extension Notification.Name { static let stopListening = Notification.Name("stopListening") }
