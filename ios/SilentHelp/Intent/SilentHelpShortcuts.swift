import AppIntents

struct SilentHelpShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckWithSilentHelp(),
                    phrases: ["Check with \(.applicationName)", "Check a message with \(.applicationName)"],
                    shortTitle: "Check a message",
                    systemImageName: "heart.text.square")
    }
}
