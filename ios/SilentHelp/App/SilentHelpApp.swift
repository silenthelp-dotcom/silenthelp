import SwiftUI
import SilentHelpCore

@main
struct SilentHelpApp: App {
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-gallery") {
                DesignGallery()
            } else {
                RootView().environment(router)
            }
            #else
            RootView().environment(router)
            #endif
        }
    }
}

struct RootView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            ZStack {
                Backdrop()
                VStack(spacing: 0) {
                    TopBar(title: "SilentHelp")
                    Spacer()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { _ in Color.clear }
        }
        .preferredColorScheme(.dark)
    }
}
