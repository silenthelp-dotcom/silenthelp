import SwiftUI
import UIKit
import UserNotifications
import SilentHelpCore

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Set before launch finishes so a tap that cold-launches the app is delivered.
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        Notifier.requestAuthorization()
        #if DEBUG
        DebugIntentRunner.runIfRequested()
        #endif
        return true
    }
}

@main
struct SilentHelpApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = AppRouter.shared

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
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            let store = AppStore.shared
            store.reloadIfNeeded()
            store.purgeExpired()
            store.senderHistory.sweep()
        }
    }
}

#if DEBUG
/// Simulator check only: `-checkMessage "<text>" [-checkSender "<name>"]` runs the
/// intent's perform() once at launch, exactly as Shortcuts would.
enum DebugIntentRunner {
    static func runIfRequested() {
        let d = UserDefaults.standard
        guard let msg = d.string(forKey: "checkMessage") else { return }
        let sender = d.string(forKey: "checkSender")
        Task.detached {
            // Give the authorization prompt a moment on first run.
            try? await Task.sleep(for: .seconds(2))
            _ = try? await CheckWithSilentHelp(message: msg, sender: sender).perform()
        }
    }
}
#endif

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
