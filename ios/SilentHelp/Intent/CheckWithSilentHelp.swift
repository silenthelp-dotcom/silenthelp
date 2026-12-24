import AppIntents
import Foundation

/// Run from a Shortcuts "When I get a message" automation. Runs in the app process,
/// in the background; never opens the app and never shows a dialog.
struct CheckWithSilentHelp: AppIntent {
    static let title: LocalizedStringResource = "Check with SilentHelp"
    static let description = IntentDescription("Checks a message from a friend and lets you know if they might need help.")
    static let openAppWhenRun = false

    /// Defaults to "" so an attachment-only message or missing input runs quietly instead of prompting.
    @Parameter(title: "Message", default: "")
    var message: String

    @Parameter(title: "Sender")
    var sender: String?

    init() {}
    init(message: String, sender: String?) {
        self.message = message
        self.sender = sender
    }

    func perform() async throws -> some IntentResult {
        let analyzer = await MainActor.run {
            let store = AppStore.shared
            store.reloadIfNeeded()
            store.purgeExpired()  // background runs never reach the foreground purge
            store.settings.lastIntentRun = Date()
            store.save()
            return Analyzer.shared
        }
        _ = await analyzer.analyzeIncoming(text: message, sender: sender)
        return .result()
    }
}
