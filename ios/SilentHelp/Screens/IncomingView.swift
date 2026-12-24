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
        Group { content }
            .onChange(of: coaching) { copied = nil }
    }

    @ViewBuilder
    private var content: some View {
        if let c = coaching {
            if c.danger || urgent {
                GlassCard(selected: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        if urgent {
                            GlassPill(text: "SERIOUS · URGENT", tint: Theme.urgent)
                        } else {
                            GlassPill(text: "Get support")
                        }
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
                        ForEach(Array(c.avoid.enumerated()), id: \.offset) { _, a in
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
            if !(c.danger || urgent) {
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

/// What IncomingView shows. The item id is reused when the same sender writes again
/// (Analyzer keeps one pending item per sender), so a new `created` means a new message.
struct IncomingState {
    private(set) var item: IncomingItem?
    private(set) var loaded = false
    var showPopup = false
    var coaching: Coaching?
    /// Bumped per message shown; coaching requests for an older generation are dropped.
    private(set) var generation = 0

    var alert: SilentHelpCore.Alert? { item.map { Decision.alert(level: $0.level, tier3: $0.result.tier3, isJoke: $0.result.isJoke) } }

    /// Loads `stored` if it is a different message than the one shown (or the first load).
    /// Returns true when coaching must be (re)requested. A vanished item keeps the shown snapshot.
    @discardableResult
    mutating func load(_ stored: IncomingItem?) -> Bool {
        if loaded {
            guard let stored, stored.created != item?.created else { return false }
        }
        loaded = true
        item = stored
        showPopup = UrgentPopup.shouldShow(stored)
        coaching = nil
        generation += 1
        return stored != nil
    }

    /// The stored item is still the message this screen showed (safe to close / dismiss).
    func isShowing(_ stored: IncomingItem?) -> Bool {
        guard let item, let stored else { return false }
        return stored.created == item.created
    }
}

/// A friend's message the notification opened. The text is purged when the screen closes.
struct IncomingView: View {
    let itemID: UUID
    @State private var state = IncomingState()
    @State private var drafting = false

    private var name: String { NotificationCopy.name(state.item?.sender) }
    private var stored: IncomingItem? { AppStore.shared.pendingIncoming[itemID] }

    var body: some View {
        ScreenScaffold(title: state.item == nil ? "Message" : "Help \(name)") {
            if let item = state.item, let alert = state.alert {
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
                CoachingSection(coaching: state.coaching, onTrustedAdult: { drafting = true }, startIndex: 2,
                                urgent: alert == .urgent)
            } else if state.loaded {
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
            if state.showPopup, let item = state.item {
                UrgentPopup(sender: item.sender) {
                    if state.isShowing(stored) { AppStore.shared.dismissPopup(itemID) }
                    withAnimation(.easeOut(duration: 0.25)) { state.showPopup = false }
                }
            }
        }
        .sheet(isPresented: $drafting) { DraftView(kind: .friend) }
        .onAppear { if !state.loaded { state.load(stored) } }
        // A newer message from the same sender reuses this id: show it, re-arm the popup, re-coach.
        .onChange(of: stored?.created) { state.load(stored) }
        .task(id: state.generation) {
            guard let i = state.item, let alert = state.alert else { return }
            let gen = state.generation
            let c = i.text.isEmpty ? Coach.fallback(level: i.level, urgent: alert == .urgent)
                                   : await Coach.get(friend: [i.text], level: i.level, urgent: alert == .urgent)
            if gen == state.generation && !Task.isCancelled { state.coaching = c }
        }
        .onDisappear {
            if state.isShowing(stored) { AppStore.shared.closeIncoming(itemID) }
        }
    }
}
