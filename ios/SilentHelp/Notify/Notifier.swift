import Foundation
import UserNotifications
import SilentHelpCore

@MainActor
protocol Notifying: Sendable {
    func post(_ alert: Alert, sender: String?, itemID: UUID) async
}

/// Exact notification wording. `NotifyStyle` changes GENTLE alerts only:
/// `.gentle` has no title, `.direct` adds the title "Check on {Name}" (same body).
/// Urgent and check-in copy never depend on style.
enum NotificationCopy {
    static func name(_ sender: String?) -> String {
        let n = sender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "A friend" : n
    }

    static func make(_ alert: Alert, sender: String?, style: NotifyStyle) -> (title: String?, body: String) {
        let n = name(sender)
        switch alert {
        case .urgent:
            return ("This sounds serious", "Tap for what to say and who to call.")
        case .gentle:
            let body = "\(n) might be going through something. Want help with what to say?"
            return (style == .direct ? "Check on \(n)" : nil, body)
        case .checkIn:
            return (nil, "\(n) has joked about this a lot this week — might be worth checking in.")
        case .none:
            return (nil, "")
        }
    }
}

enum NotificationKeys {
    static let itemID = "itemID"
}

@MainActor
final class Notifier: Notifying {
    private let store: AppStore
    init(store: AppStore) { self.store = store }

    func post(_ alert: Alert, sender: String?, itemID: UUID) async {
        guard alert != .none else { return }
        let copy = NotificationCopy.make(alert, sender: sender, style: store.settings.notifyStyle)
        let content = UNMutableNotificationContent()
        if let t = copy.title { content.title = t }
        content.body = copy.body
        content.sound = .default
        content.userInfo = [NotificationKeys.itemID: itemID.uuidString]
        content.threadIdentifier = "friend-check"
        content.interruptionLevel = Self.interruptionLevel(for: alert)
        let req = UNNotificationRequest(identifier: itemID.uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }

    /// Built with the time-sensitive entitlement (SILENTHELP_TIMESENSITIVE=YES in project.yml).
    #if TIMESENSITIVE_YES
    nonisolated static let timeSensitiveEnabled = true
    #else
    nonisolated static let timeSensitiveEnabled = false
    #endif

    /// Urgent alerts are time-sensitive (they break through Focus / Sleep once the user allows
    /// SilentHelp there) when built with the entitlement; everything else is `.active`.
    nonisolated static func interruptionLevel(for alert: Alert) -> UNNotificationInterruptionLevel {
        alert == .urgent && timeSensitiveEnabled ? .timeSensitive : .active
    }

    /// Full alerts, not provisional: provisional delivers quietly, which is wrong for urgent.
    /// Async API on purpose: a completion closure formed here would be main-actor isolated and
    /// trap when UserNotifications calls it on its own queue.
    nonisolated static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    nonisolated static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

/// Shows notifications while the app is open and routes a tap to `.incoming(itemID)`.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Completion-handler form on purpose: the `async` form completes off the main thread, and
    /// UIKit then asserts in its state-restoration snapshot (crashed on a real banner tap).
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo[NotificationKeys.itemID] as? String)
            .flatMap(UUID.init(uuidString:))
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            if let id { AppRouter.shared.path = [.incoming(id)] }
            done()
        }
    }
}
