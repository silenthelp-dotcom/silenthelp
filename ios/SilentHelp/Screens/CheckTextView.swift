import SwiftUI
import SilentHelpCore

/// Check something you're about to send (or wrote). Runs `Analyzer.analyzeSelf(.checkText)`;
/// only the result is recorded, never the text.
struct CheckTextView: View {
    var initialText = ""
    var autoRun = false
    @State private var text = ""
    @State private var outcome: (result: ScanResult, level: Int, alert: SilentHelpCore.Alert)?
    @State private var working = false
    @State private var drafting = false
    @State private var started = false
    @FocusState private var focused: Bool
    @Environment(AppRouter.self) private var router

    var body: some View {
        ScreenScaffold(title: "Check text") {
            Text("Check text").kickerStyle().fadeUp(index: 0)
            Text("How does this read?")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fadeUp(index: 1)
            GlassInput(text: $text, placeholder: "Type or paste what you wrote…")
                .focused($focused)
                .fadeUp(index: 2)
            PrimaryButton(title: working ? "Checking…" : "Check") { run() }
                .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                .fadeUp(index: 3)

            if let o = outcome { resultCard(o).fadeUp(index: 0) }
        }
        .sheet(isPresented: $drafting) { DraftView(kind: .myself) }
        .onAppear {
            guard !started else { return }
            started = true
            text = initialText
            if autoRun { run() }
        }
        .onDisappear { text = ""; outcome = nil }
    }

    @ViewBuilder
    private func resultCard(_ o: (result: ScanResult, level: Int, alert: SilentHelpCore.Alert)) -> some View {
        let copy = Self.copy(isJoke: o.result.isJoke, alert: o.alert)
        GlassCard(selected: o.alert == .urgent) {
            VStack(alignment: .leading, spacing: 12) {
                ResultPills(isJoke: o.result.isJoke, alert: o.alert)
                Text(copy.title).font(Theme.font(20, weight: .bold)).foregroundStyle(.white)
                Text(copy.body).font(Theme.font(15)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if o.alert == .urgent {
                    CrisisButtons()
                    DraftInMessagesButton(recipient: AppStore.shared.settings.trustedContact, message: DraftCopy.myself)
                } else if o.alert != .none {
                    GlassButton(title: "Talk to a trusted adult", systemImage: "person.2.fill") { drafting = true }
                    GlassButton(title: "Crisis resources", systemImage: "heart.fill") { router.path.append(.resources) }
                }
            }
        }
    }

    static func copy(isJoke: Bool, alert: SilentHelpCore.Alert) -> (title: String, body: String) {
        switch alert {
        case .urgent:
            return ("This sounds serious", "If you're thinking about hurting yourself, you deserve support right now. You don't have to handle this alone.")
        case .gentle:
            return ("Sounds like a lot", "It might help to tell someone you trust how you're really doing.")
        case .checkIn:
            return ("You've joked about this a lot lately", "Totally fine if it's just jokes. If some of it is real, it's okay to say so to someone.")
        case .none:
            return isJoke
                ? ("Reads like a joke", "Sounds like venting about something, not saying you're unsafe. If it's more than a joke, it's okay to say so.")
                : ("Nothing worrying here", "Nothing in this reads as a concern.")
        }
    }

    /// Urgent rules results are never downgraded; otherwise the deep result is shown as-is, so the
    /// displayed level and alert always come from the same value.
    static func merge(quick: (ScanResult, Int, SilentHelpCore.Alert),
                      deep: (ScanResult, Int, SilentHelpCore.Alert)) -> (result: ScanResult, level: Int, alert: SilentHelpCore.Alert) {
        if quick.2 == .urgent && deep.2 != .urgent { return (deep.0, max(deep.1, quick.1), .urgent) }
        return (deep.0, deep.1, deep.2)
    }

    private func run() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !working else { return }
        focused = false
        working = true
        Task {
            // Rules first (instant); the deep check can only upgrade the shown result.
            let quick = Detector.scan(t, history: [])
            let qa = Decision.alert(level: quick.level, tier3: quick.tier3, isJoke: quick.isJoke)
            withAnimation(.easeOut(duration: 0.25)) { outcome = (quick, quick.level, qa) }
            let r = await Analyzer.shared.analyzeSelf(text: t, source: .checkText)
            let merged = Self.merge(quick: (quick, quick.level, qa), deep: r)
            withAnimation(.easeOut(duration: 0.25)) { outcome = merged }
            working = false
        }
    }
}
