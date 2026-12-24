import SwiftUI
import UIKit
import UserNotifications

struct SetupView: View {
    @Environment(\.openURL) private var openURL
    @State private var opened = Date()
    @State private var showComingSoon = false
    private var store: AppStore { AppStore.shared }

    private let steps: [(icon: String, title: String, detail: String)] = [
        ("square.grid.2x2", "Open Shortcuts, then Automation", "Open the Shortcuts app, tap the Automation tab, then tap + (New Automation)."),
        ("plus.message", "Choose Message", "Tap Sender and choose the friends you want SilentHelp to look out for — you can pick as many as you like. Then choose Run Immediately and tap Next."),
        ("slider.horizontal.3", "Add \"Check with SilentHelp\"", "Tap New Blank Automation, then Add Action, search SilentHelp and pick Check with SilentHelp."),
        ("bolt.fill", "Pass the message in", "Tap the Message field and choose Shortcut Input (set Sender to Sender if shown). Tap Done."),
    ]

    private var tested: Bool {
        guard let d = store.settings.lastIntentRun else { return false }
        return d >= opened
    }

    var body: some View {
        ScreenScaffold(title: "Setup") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("1 · Add the shortcut").kickerStyle()
                    Text("SilentHelp checks messages through a Shortcuts automation. Nothing leaves your phone unless you turn on Smarter checks.")
                        .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                    PrimaryButton(title: "Add the shortcut") {
                        if let url = Links.shortcutURL { openURL(url) } else { showComingSoon = true }
                    }
                    if showComingSoon {
                        Text("Link coming soon. Follow the steps below to add it by hand.")
                            .font(Theme.font(13)).foregroundStyle(Theme.blueText)
                    }
                }
            }.fadeUp(index: 0)

            GlassCard {
                VStack(alignment: .leading, spacing: 16) {
                    Text("2 · Set up the automation").kickerStyle()
                    Text("Wording can differ slightly by iOS version.")
                        .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: s.icon)
                                .font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.blueText)
                                .frame(width: 44, height: 44)
                                .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(i + 1). \(s.title)").font(Theme.font(15, weight: .medium)).foregroundStyle(.white)
                                Text(s.detail).font(Theme.font(13)).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
            }.fadeUp(index: 1)

            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("3 · Test it").kickerStyle()
                    Text("Send yourself a message. When the automation runs, this turns green.")
                        .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                    HStack(spacing: 8) {
                        Image(systemName: tested ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(tested ? Color.green : Theme.secondary)
                        Text(tested ? "✓ It worked" : "Waiting for a message…")
                            .font(Theme.font(15, weight: .medium)).foregroundStyle(.white)
                    }
                }
            }.fadeUp(index: 2)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("4 · Keyboard (optional)").kickerStyle()
                    Text("Add the SilentHelp keyboard to get a check-in while you type. Allow Full Access is not required.")
                        .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                    Text("The SilentHelp keyboard keeps its own joke counter on this phone; remove the keyboard in Settings to erase it.")
                        .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    GlassButton(title: "Open Settings", systemImage: "gearshape") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
                    }
                }
            }.fadeUp(index: 3)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Alerts").kickerStyle()
                    Text("Turn on notifications so SilentHelp can tell you when a friend may need you.")
                        .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                    GlassButton(title: "Turn on alerts", systemImage: "bell.badge") {
                        Task { @MainActor in
                            if await Notifier.authorizationStatus() == .denied {
                                if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
                            } else { await Notifier.requestAuthorization() }
                        }
                    }
                }
            }.fadeUp(index: 4)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Focus and Sleep").kickerStyle()
                    Text("Let urgent alerts through Focus and Sleep: open Settings → Focus, pick each Focus (Sleep too), tap Apps, and add SilentHelp.")
                        .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Wording can differ slightly by iOS version.")
                        .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    GlassButton(title: "Open Settings", systemImage: "moon.fill") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
                    }
                }
            }.fadeUp(index: 5)
        }
        .onAppear { opened = Date() }
    }
}
