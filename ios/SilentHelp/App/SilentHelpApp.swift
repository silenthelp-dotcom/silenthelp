import SwiftUI
import UIKit
import UserNotifications
import SilentHelpCore

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Set before launch finishes so a tap that cold-launches the app is delivered.
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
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
            } else if ProcessInfo.processInfo.arguments.contains("-keyboardPreview") {
                KeyboardPreviewView()
            } else if ProcessInfo.processInfo.arguments.contains("-keyboardHost") {
                KeyboardHostView().ignoresSafeArea(.container, edges: .bottom).background(Color.black)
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
            store.rollWeekIfNeeded()
            store.purgeExpired()
            store.senderHistory.sweep()
            // Foreground only (background intent launches never reach .active). The first prompt
            // comes from Setup's "Turn on alerts"; later foregrounds ask only if the user has been
            // through Setup, never answered, and Setup isn't on screen.
            let onSetup = router.path.last == .setup
            Task { @MainActor in
                guard UserDefaults.standard.bool(forKey: RootView.setupSeenKey), !onSetup,
                      await Notifier.authorizationStatus() == .notDetermined else { return }
                await Notifier.requestAuthorization()
            }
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
            DashboardView()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in destination(route) }
        }
        .preferredColorScheme(.dark)
        #if DEBUG
        .onAppear { DebugRoute.openIfRequested(router) }
        #endif
        .onAppear { Self.showSetupOnFirstLaunch(router) }
    }

    static let setupSeenKey = "setupSeen"

    /// Setup is shown once on first launch (and again after Delete everything); also reachable from Settings.
    static func showSetupOnFirstLaunch(_ router: AppRouter) {
        let d = UserDefaults.standard
        guard router.path.isEmpty, !d.bool(forKey: setupSeenKey) else { return }
        #if DEBUG
        if d.string(forKey: "openRoute") != nil { return }
        #endif
        d.set(true, forKey: setupSeenKey)
        router.path = [.setup]
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .check:
            #if DEBUG
            CheckTextView(initialText: UserDefaults.standard.string(forKey: "checkText") ?? "",
                          autoRun: UserDefaults.standard.string(forKey: "checkText") != nil)
            #else
            CheckTextView()
            #endif
        case .incoming(let id): IncomingView(itemID: id)
        case .helper: HelperView()
        case .draft: DraftView(kind: .myself)
        case .resources: ResourcesView()
        case .dashboard: DashboardView()
        case .setup: SetupView()
        case .settings: SettingsView()
        case .voice: VoiceView()
        case .care: CareView()
        case .weekly: WeeklyView()
        case .wearables: WearablesView()
        }
    }
}

#if DEBUG
/// Simulator check only: `-openRoute check|helper|draft|resources|incoming`.
/// `incoming` opens the most recent pending item; `-checkText "<text>"` prefills and runs Check text.
enum DebugRoute {
    @MainActor
    static func openIfRequested(_ router: AppRouter) {
        let d = UserDefaults.standard
        guard router.path.isEmpty, let r = d.string(forKey: "openRoute") else { return }
        switch r {
        case "check": router.path = [.check]
        case "helper": router.path = [.helper]
        case "draft": router.path = [.draft]
        case "resources": router.path = [.resources]
        case "setup": router.path = [.setup]
        case "settings": router.path = [.settings]
        case "voice": router.path = [.voice]
        case "care": router.path = [.care]
        case "weekly":
            if d.bool(forKey: "seedWeekly") {
                let s = AppStore.shared
                var w = WeeklyPlan.empty()
                w.addGoal("Sleep by 11"); w.addGoal("Walk outside")
                for (i, m) in [DayMark.done, .done, .partial, .missed].enumerated() { w.set(m, goal: "Sleep by 11", day: i) }
                for (i, m) in [DayMark.done, .done].enumerated() { w.set(m, goal: "Walk outside", day: i) }
                w.note = "Rough Wednesday, better after."
                s.weekly = w; s.save()
            }
            router.path = [.weekly]
        case "wearables":
            if d.bool(forKey: "seedWearables"),
               let days = try? CSVImport.parse(WearablesView.debugCSV) {
                let s = AppStore.shared
                s.wearables = days; s.save()
            }
            router.path = [.wearables]
        case "incoming":
            if let i = AppStore.shared.pendingIncoming.values.max(by: { $0.created < $1.created }) {
                router.path = [.incoming(i.id)]
            }
        default: break
        }
    }
}
#endif
