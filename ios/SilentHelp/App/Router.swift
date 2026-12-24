import SwiftUI
import Observation

enum Route: Hashable {
    case dashboard, check, incoming(UUID), helper, voice, care, weekly, wearables, draft, setup, settings, resources
}

@MainActor
@Observable
final class AppRouter {
    /// Shared so a notification tap (NotificationDelegate) can navigate.
    static let shared = AppRouter()
    var path: [Route] = []
}
