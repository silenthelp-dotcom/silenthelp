import SwiftUI

struct SettingsView: View {
    @Environment(AppRouter.self) private var router
    @State private var confirmDelete = false
    private var store: AppStore { AppStore.shared }

    var body: some View {
        @Bindable var store = AppStore.shared
        ScreenScaffold(title: "Settings") {
            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(get: { store.settings.smarterChecks },
                                         set: { store.settings.smarterChecks = $0; store.save() })) {
                        Text("Smarter checks").font(Theme.font(16, weight: .medium)).foregroundStyle(.white)
                    }
                    .tint(Theme.blue)
                    Text("Sends the message — plus up to 8 earlier messages from that friend, and your own Check text, Voice and coaching requests — to the SilentHelp server, which uses an AI provider for a deeper check. Off = everything stays on this phone.")
                        .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                }
            }.fadeUp(index: 0)

            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Your name").kickerStyle()
                    TextField("", text: Binding(get: { store.settings.userName ?? "" },
                                                set: { store.settings.userName = $0.isEmpty ? nil : $0; store.save() }),
                              prompt: Text("Optional").foregroundStyle(Theme.secondary))
                        .font(Theme.font(16)).foregroundStyle(.white)
                    Divider().overlay(Color.white.opacity(0.15))
                    Text("Trusted contact").kickerStyle()
                    TextField("", text: Binding(get: { store.settings.trustedContact ?? "" },
                                                set: { store.settings.trustedContact = $0.isEmpty ? nil : $0; store.save() }),
                              prompt: Text("Name or number").foregroundStyle(Theme.secondary))
                        .font(Theme.font(16)).foregroundStyle(.white)
                }
            }.fadeUp(index: 1)

            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Notification style").kickerStyle()
                    Picker("Notification style", selection: Binding(get: { store.settings.notifyStyle },
                                                                    set: { store.settings.notifyStyle = $0; store.save() })) {
                        Text("Gentle").tag(NotifyStyle.gentle)
                        Text("Direct").tag(NotifyStyle.direct)
                    }
                    .pickerStyle(.segmented)
                    Text("Only changes the wording of gentle alerts. Urgent alerts always look the same.")
                        .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                }
            }.fadeUp(index: 2)

            GlassButton(title: "Setup guide", systemImage: "bolt.horizontal.circle") { router.path.append(.setup) }
                .fadeUp(index: 3)

            VStack(alignment: .leading, spacing: 8) {
                GlassButton(title: "Delete everything", systemImage: "trash", tint: Theme.urgent) { confirmDelete = true }
                Text("The SilentHelp keyboard keeps its own joke counter on this phone; remove the keyboard in Settings to erase it.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fadeUp(index: 4)
        }
        .confirmationDialog("Delete everything?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) {
                AppStore.shared.wipeEverything()
                router.path = []
                RootView.showSetupOnFirstLaunch(router)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Erases your history, settings and saved checks from this phone. This can't be undone.")
        }
    }
}
