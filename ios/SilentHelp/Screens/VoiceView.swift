import SwiftUI
import Speech
import SilentHelpCore

/// Voice agent: hold the mic to talk (on-device recognition only) or type. Each user turn is
/// checked with `Analyzer.analyzeSelf(.voice)`. The transcript lives in memory and is cleared on leave.
struct VoiceView: View {
    struct Bubble: Identifiable {
        let id = UUID()
        let turn: ChatTurn
        var tag: TurnTag?
    }

    @State private var bubbles: [Bubble] = []
    @State private var guide: Guide = .reflect
    @State private var speakReplies = false
    @State private var typed = ""
    @State private var listening = false
    @State private var partial = ""
    @State private var thinking = false
    @State private var micDenied = false
    @State private var micError = false
    @State private var showUrgent = false
    @State private var work: Task<Void, Never>?
    @State private var generation = 0
    @State private var listenGen = 0
    @State private var input = SpeechInput()
    @State private var speaker = Speaker()
    @FocusState private var typing: Bool

    private var micAvailable: Bool { input.isAvailableOnDevice && !micDenied && !micError }
    private var micNote: String? {
        if micDenied { return "Microphone or speech access is off, so type instead. You can turn it on in Settings." }
        if !input.isAvailableOnDevice { return "On-device speech recognition isn't available here, so type instead." }
        if micError { return "Couldn't start the microphone, so type instead." }
        return nil
    }

    var body: some View {
        ZStack {
            ScreenScaffold(title: "Voice agent") {
                Text("Voice agent").kickerStyle().fadeUp(index: 0)
                Text("Talk it through")
                    .font(Theme.font(26, weight: .bold)).foregroundStyle(.white).fadeUp(index: 1)
                guidePills.fadeUp(index: 2)

                if bubbles.isEmpty && !listening {
                    Text("Hold the mic and talk, or type below. Speech is turned into text on your iPhone. Nothing is saved. With Smarter checks off, nothing leaves this phone.")
                        .font(Theme.font(15)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(bubbles) { b in bubbleView(b) }
                if listening || !partial.isEmpty {
                    bubbleText(partial.isEmpty ? "Listening…" : partial, isUser: true).opacity(0.7)
                }
                if thinking {
                    bubbleText("…", isUser: false)
                }
                controls
            }
            if showUrgent {
                UrgentPopup(sender: nil, isSelf: true) { withAnimation { showUrgent = false } }
                    .zIndex(1)
            }
        }
        .onAppear {
            micDenied = SpeechInput.isDenied
            #if DEBUG
            // Simulator check only: `-voiceText "<text>"` sends one typed turn.
            if let t = UserDefaults.standard.string(forKey: "voiceText"), bubbles.isEmpty {
                Task { try? await Task.sleep(for: .seconds(1)); send(t) }
            }
            #endif
        }
        .onDisappear { stopAll(); bubbles = []; partial = ""; typed = "" }
    }

    // MARK: pieces

    private var guidePills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Guide.allCases) { g in
                    Button { guide = g } label: {
                        GlassPill(text: g.title, tint: guide == g ? Theme.blue : nil,
                                  foreground: guide == g ? Theme.blueText : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(guide == g ? .isSelected : [])
                }
            }
        }
    }

    private func bubbleView(_ b: Bubble) -> some View {
        let isUser = b.turn.role == .user
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
            bubbleText(b.turn.text, isUser: isUser)
            if isUser, let t = b.tag, t.isJoke || t.alert == .urgent {
                ResultPills(isJoke: t.isJoke, alert: t.alert == .urgent ? .urgent : .none)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private func bubbleText(_ text: String, isUser: Bool) -> some View {
        Text(text)
            .font(Theme.font(16)).foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background {
                if isUser {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.blue)
                } else {
                    Color.clear.glassSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private var controls: some View {
        VStack(spacing: 14) {
            micButton
            if let n = micNote {
                Text(n).font(Theme.font(13)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                TextField("", text: $typed, prompt: Text("Type instead…").foregroundStyle(Theme.secondary))
                    .font(Theme.font(16)).foregroundStyle(.white)
                    .focused($typing)
                    .submitLabel(.send)
                    .onSubmit { sendTyped() }
                    .padding(.horizontal, 18).frame(minHeight: 46)
                    .glassSurface(Capsule())
                Button { sendTyped() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 46, height: 46).background(Theme.blue, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                .accessibilityLabel("Send")
            }
            HStack(spacing: 10) {
                Button { speakReplies.toggle(); if !speakReplies { speaker.stop() } } label: {
                    GlassPill(text: "Speak replies", tint: speakReplies ? Theme.blue : nil,
                              foreground: speakReplies ? Theme.blueText : nil)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(speakReplies ? .isSelected : [])
                Button { stopAll() } label: { GlassPill(text: "Stop") }
                    .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
    }

    private var micButton: some View {
        ZStack {
            if micAvailable {
                Circle()
                    .fill(RadialGradient(colors: [Theme.blue.opacity(0.55), .clear], center: .center,
                                         startRadius: 4, endRadius: listening ? 70 : 52))
                    .frame(width: 140, height: 140)
                    .allowsHitTesting(false)
            }
            Image(systemName: listening ? "waveform" : "mic.fill")
                .font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .glassSurface(Circle(), selected: listening)
                .opacity(micAvailable ? 1 : 0.35)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !listening { beginListening() } }
                    .onEnded { _ in endListening() })
                .allowsHitTesting(micAvailable)
        }
        .frame(height: 100)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold to talk")
        .accessibilityHint(micAvailable ? "Hold, speak, then release" : "Unavailable, use the text field")
    }

    // MARK: actions

    private func beginListening() {
        guard micAvailable else { return }
        listenGen += 1
        listening = true            // set first so the held gesture doesn't re-enter
        speaker.stop()
        typing = false
        Task {
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                let p = await SpeechInput.requestPermission()
                if p == .denied { micDenied = true; listening = false; return }
            } else if SpeechInput.isDenied {
                micDenied = true; listening = false; return
            }
            guard listening else { return }   // released while the prompt was up
            do { try input.start { partial = $0 } }
            catch { micError = true; listening = false }
        }
    }

    private func endListening() {
        guard listening else { return }
        listening = false
        partial = ""
        listenGen += 1
        let g = listenGen
        Task {
            let heard = await input.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            guard g == listenGen, !heard.isEmpty else { return }   // a newer session / Stop owns the input now
            send(heard)
        }
    }

    private func sendTyped() {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        typed = ""
        send(t)
    }

    /// Crisis UI comes from the rules immediately; the deep check can only upgrade it.
    /// A new send or Stop invalidates any older turn (generation check after every await).
    private func send(_ text: String) {
        work?.cancel()
        generation += 1
        let gen = generation
        let quick = VoiceReplies.quickTag(text)
        let bubble = Bubble(turn: ChatTurn(role: .user, text: text), tag: quick)
        withAnimation(.easeOut(duration: 0.2)) { bubbles.append(bubble) }
        var urgentShown = quick.alert == .urgent
        if urgentShown { withAnimation { showUrgent = true } }
        thinking = true
        let history = bubbles.map(\.turn)
        let chosen = guide

        work = Task { @MainActor in
            @MainActor func live() -> Bool { gen == generation && !Task.isCancelled }
            @MainActor func addBot(_ reply: String) {
                thinking = false
                withAnimation(.easeOut(duration: 0.2)) { bubbles.append(Bubble(turn: ChatTurn(role: .bot, text: reply))) }
                if speakReplies { speaker.speak(reply) }
            }
            if urgentShown { addBot(VoiceChat.safeFallback) }   // no waiting on a model
            let startedUrgent = urgentShown
            async let model: String? = startedUrgent ? nil : VoiceReplies.get(messages: history, guide: chosen, urgent: false)

            let tag = await VoiceReplies.tag(text, analyzer: Analyzer.shared)
            let merged = VoiceReplies.merge(quick: quick, deep: tag)
            // Safety beats supersession: an urgent upgrade is always shown, even for an older turn.
            guard let i = bubbles.firstIndex(where: { $0.id == bubble.id }) else { return }   // view left
            if live() || merged.alert == .urgent { bubbles[i].tag = merged }
            if merged.alert == .urgent && !urgentShown { urgentShown = true; withAnimation { showUrgent = true } }

            let upgraded = merged.alert == .urgent && !startedUrgent
            if upgraded && live() { addBot(VoiceChat.safeFallback) }   // 988 line, not a chatty reply
            if let reply = await model, !upgraded {
                guard live() else { return }
                addBot(reply)
            }
        }
    }

    private func stopAll() {
        listenGen += 1
        work?.cancel()
        generation += 1
        if listening { listening = false; partial = "" }
        input.cancel()
        speaker.stop()
        thinking = false
    }
}
