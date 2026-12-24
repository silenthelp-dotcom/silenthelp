import SwiftUI
import Observation

enum Route: Hashable {
    case dashboard, check, incoming(UUID), helper, voice, care, weekly, wearables, draft, setup, settings, resources
}

@Observable
final class AppRouter {
    var path: [Route] = []
}
