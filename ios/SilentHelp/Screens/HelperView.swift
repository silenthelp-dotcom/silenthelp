import SwiftUI
import SilentHelpCore

/// Help a Friend, free-form: paste what the friend said and get coaching.
/// Nothing pasted here is stored; it lives only in this screen's state.
struct HelperView: View {
    @State private var text = ""
    @State private var result: ScanResult?
    @State private var level = 0
    @State private var coaching: Coaching?
    @State private var working = false
    @State private var drafting = false
    @FocusState private var focused: Bool

    var body: some View {
        ScreenScaffold(title: "Help a friend") {
            Text("Help a friend").kickerStyle().fadeUp(index: 0)
            Text("What did they say?")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fadeUp(index: 1)
            GlassInput(text: $text, placeholder: "Paste or type their message…")
                .focused($focused)
                .fadeUp(index: 2)
            PrimaryButton(title: working ? "Thinking…" : "Help me reply") { run() }
                .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                .fadeUp(index: 3)
            Text("Stays on this screen — nothing you paste is saved.")
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .fadeUp(index: 4)

            if let result {
                ResultPills(isJoke: result.isJoke, alert: Decision.alert(level: level, tier3: result.tier3, isJoke: result.isJoke))
                    .padding(.top, 4)
                CoachingSection(coaching: coaching, onTrustedAdult: { drafting = true },
                                urgent: Decision.alert(level: level, tier3: result.tier3, isJoke: result.isJoke) == .urgent)
            }
        }
        .sheet(isPresented: $drafting) { DraftView(kind: .friend) }
        .onDisappear {
            text = ""; result = nil; coaching = nil
        }
    }

    private func run() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        focused = false
        working = true
        coaching = nil
        let r = Detector.scan(t)
        result = r
        level = r.level
        Task {
            coaching = await Coach.get(friend: [t], level: r.level,
                                       urgent: Decision.alert(level: r.level, tier3: r.tier3, isJoke: r.isJoke) == .urgent)
            working = false
        }
    }
}
