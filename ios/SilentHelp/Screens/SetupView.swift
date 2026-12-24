import SwiftUI
import UIKit

struct SetupView: View {
    @Environment(\.openURL) private var openURL
    @State private var opened = Date()
    @State private var showComingSoon = false
    private var store: AppStore { AppStore.shared }

    private let steps: [(icon: String, title: String, detail: String)] = [
        ("square.grid.2x2", "Open Shortcuts, then Automation", "In the Shortcuts app, tap the Automation tab."),
        ("plus.message", "New Automation, then Message", "Tap +, choose Message, and pick who or what to watch."),
        ("slider.horizontal.3", "Choose \"Check with SilentHelp\"", "Pass it the Message, and the Sender too."),
        ("bolt.fill", "Run Immediately", "Pick Run Immediately so it works without a tap."),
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
                    GlassButton(title: "Turn on alerts", systemImage: "bell.badge") { Notifier.requestAuthorization() }
                }
            }.fadeUp(index: 4)
        }
        .onAppear { opened = Date() }
    }
}
