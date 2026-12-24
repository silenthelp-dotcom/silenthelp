import SwiftUI

/// Crisis resources: 988, Crisis Text Line, 911, trusted adult.
struct ResourcesView: View {
    @Environment(\.openURL) private var openURL
    @State private var drafting = false

    var body: some View {
        ScreenScaffold(title: "Crisis resources") {
            Text("Free · 24/7 · confidential").kickerStyle().fadeUp(index: 0)
            Text("Someone is there right now.")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .fadeUp(index: 1)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("988 Suicide & Crisis Lifeline").font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                    Text("Call or text 988, any time.").font(Theme.font(15)).foregroundStyle(Theme.secondary)
                    HStack(spacing: 10) {
                        GlassButton(title: "Call 988", systemImage: "phone.fill") { openURL(Links.call988) }
                        GlassButton(title: "Text 988", systemImage: "message.fill") { openURL(Links.text988) }
                    }
                }
            }
            .fadeUp(index: 2)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Crisis Text Line").font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                    Text("Text HOME to 741741.").font(Theme.font(15)).foregroundStyle(Theme.secondary)
                    GlassButton(title: "Text HOME to 741741", systemImage: "message.fill") { openURL(Links.textCTL) }
                }
            }
            .fadeUp(index: 3)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("In immediate danger").font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                    Text("If someone could get hurt right now, call 911.").font(Theme.font(15)).foregroundStyle(Theme.secondary)
                    GlassButton(title: "Call 911", systemImage: "phone.fill", tint: Theme.urgent) { openURL(Links.call911) }
                }
            }
            .fadeUp(index: 4)

            PrimaryButton(title: "Message a trusted adult") { drafting = true }.fadeUp(index: 5)
        }
        .sheet(isPresented: $drafting) { DraftView(kind: .myself) }
    }
}
