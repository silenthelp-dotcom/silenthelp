import SwiftUI
import UIKit
import SilentHelpCore

/// Replies (each with Copy), things to avoid, and — when danger — the escalation with resources.
struct CoachingSection: View {
    let coaching: Coaching?
    let onTrustedAdult: () -> Void
    var startIndex = 0
    /// Shows the crisis buttons while coaching is still loading.
    var urgent = false
    @State private var copied: Int?

    var body: some View {
        if let c = coaching {
            if c.danger {
                GlassCard(selected: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        GlassPill(text: "SERIOUS · URGENT", tint: Theme.urgent)
                        Text(c.escalationReason ?? "Loop in a trusted adult now.")
                            .font(Theme.font(15)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        CrisisButtons()
                    }
                }
                .fadeUp(index: startIndex)
            }

            Text("What you could say").kickerStyle().padding(.top, 4).fadeUp(index: startIndex + 1)
            ForEach(Array(c.replies.enumerated()), id: \.offset) { i, reply in
                GlassCard(radius: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(reply).font(Theme.font(16)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        HStack {
                            Spacer()
                            Button {
                                UIPasteboard.general.string = reply
                                copied = i
                            } label: {
                                Label(copied == i ? "Copied" : "Copy", systemImage: copied == i ? "checkmark" : "doc.on.doc")
                                    .font(Theme.font(13, weight: .medium))
                                    .foregroundStyle(Theme.blue)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .fadeUp(index: startIndex + 2 + i)
            }

            if !c.avoid.isEmpty {
                Text("Try not to").kickerStyle().padding(.top, 4).fadeUp(index: startIndex + 5)
                GlassCard(radius: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(c.avoid, id: \.self) { a in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(Theme.urgent.opacity(0.8)).frame(width: 5, height: 5)
                                Text(a).font(Theme.font(15)).foregroundStyle(.white.opacity(0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .fadeUp(index: startIndex + 6)
            }

            GlassButton(title: "Talk to a trusted adult", systemImage: "person.2.fill", action: onTrustedAdult)
                .padding(.top, 4)
                .fadeUp(index: startIndex + 7)
            if !c.danger {
                Text("If it ever turns serious: 988 (call or text) or text HOME to 741741.")
                    .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .fadeUp(index: startIndex + 8)
            }
        } else {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Thinking about what to say…").font(Theme.font(15)).foregroundStyle(Theme.secondary)
            }
            .padding(.vertical, 8)
            if urgent { CrisisButtons() }
        }
    }
}

/// A friend's message the notification opened. The text is purged when the screen closes.
struct IncomingView: View {
    let itemID: UUID
    @State private var item: IncomingItem?
    @State private var loaded = false
    @State private var showPopup = false
    @State private var coaching: Coaching?
    @State private var drafting = false

    private var name: String { NotificationCopy.name(item?.sender) }

    var body: some View {
        ScreenScaffold(title: item == nil ? "Message" : "Help \(name)") {
            if let item {
                let alert = Decision.alert(level: item.level, tier3: item.result.tier3)
                Text("What \(name) said").kickerStyle().fadeUp(index: 0)
                GlassCard {
                    VStack(alignment: .leading, spacing: 14) {
                        ResultPills(isJoke: item.result.isJoke, alert: alert)
                        Text(item.text.isEmpty ? "Cleared for privacy after you closed it." : item.text)
                            .font(Theme.font(item.text.isEmpty ? 15 : 18))
                            .foregroundStyle(item.text.isEmpty ? Theme.secondary : .white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fadeUp(index: 1)
                CoachingSection(coaching: coaching, onTrustedAdult: { drafting = true }, startIndex: 2,
                                urgent: alert == .urgent)
            } else if loaded {
                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("This message is gone").font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                        Text("Messages are cleared after you close them, or after 24 hours.")
                            .font(Theme.font(15)).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                CrisisButtons()
            }
        }
        .overlay {
            if showPopup, let item {
                UrgentPopup(level: item.level, sender: item.sender) {
                    if isSameMessage { AppStore.shared.dismissPopup(itemID) }
                    withAnimation(.easeOut(duration: 0.25)) { showPopup = false }
                }
            }
        }
        .sheet(isPresented: $drafting) { DraftView(kind: .friend) }
        .task {
            guard !loaded else { return }
            let i = AppStore.shared.pendingIncoming[itemID]
            item = i
            loaded = true
            showPopup = UrgentPopup.shouldShow(i)
            guard let i else { return }
            coaching = i.text.isEmpty ? Coach.fallback(level: i.level)
                                      : await Coach.get(friend: [i.text], level: i.level)
        }
        .onDisappear {
            if isSameMessage { AppStore.shared.closeIncoming(itemID) }
        }
    }

    /// The id is reused when the same sender writes again; never close or dismiss a newer
    /// message than the one this screen showed.
    private var isSameMessage: Bool {
        guard let shown = item else { return false }
        return AppStore.shared.pendingIncoming[itemID]?.created == shown.created
    }
}
