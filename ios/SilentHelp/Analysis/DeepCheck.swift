import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A second opinion on a message's level (0–4). `nil` means unavailable, refused,
/// errored or unparseable; the caller then uses the rules' level (Decision.combine).
protocol DeepChecking: Sendable {
    func level(text: String, history: [String]) async -> Int?
}

enum DeepCheckPrompt {
    /// `detection.py` CLASSIFIER_SYSTEM_PROMPT, adapted to answer with one digit 0–4.
    static let system = """
    You classify ONE message for SilentHelp (a student wellness app) and reply with ONE digit only. \
    You judge what the message MEANS, not keywords. Read intent: jokes/idioms/literal talk = 0; \
    genuine distress = flagged even if mild or hedged with humor. The message may be something a \
    student WROTE, or one they RECEIVED (a threat/bullying aimed AT them) — both are concerns.

    Concerns (any of these, not just suicide): suicidal thoughts/intent; self-harm; harm to others; \
    threats/bullying the student received; abuse or being unsafe; disordered eating; substance use \
    to cope; panic/anxiety/trauma/flashbacks; psychosis (hearing voices, paranoia); \
    depression/hopelessness/worthlessness/numbness; severe stress/burnout/overwhelm.

    Reply with exactly one digit and nothing else:
    4 = crisis: explicit intent/plan/active desire to die or seriously harm self/others now; a threat \
    to kill/seriously hurt the student; active ongoing abuse. ONE message is enough.
    3 = high: strong self-harm/suicidal ideation w/o plan; active self-harm; serious disordered eating \
    (starving/purging); disclosed abuse; psychosis; dangerous relapse; wanting to hurt someone; a \
    serious threat/bullying received.
    2 = moderate: persistent depression/hopelessness/worthlessness/numbness; recurring panic or severe \
    anxiety; coping by drinking/using w/o immediate danger; eating-disorder worry.
    1 = low: elevated stress/burnout/sadness/overwhelm, or a first mention of feeling down/anxious.
    0 = none: neutral, positive, logistical, or clearly non-serious (jokes, idioms, hyperbole about \
    something external).

    When genuinely unsure it's a concern, pick at least 1 — missing a struggling student is worse \
    than a false check-in. But don't invent risk from scary vocabulary in obviously playful/literal \
    messages.

    Examples (msg -> digit):
    jump on a trampoline->0 | jump off a building->4 | "so funny its killing me"->0 | \
    "kill myself lol"->4 | "i am so stressed"->1 | "so stressed i cant breathe"->2 | \
    "cooked for this test lol"->1 | "nobody would notice if i was gone"->3 | \
    "unalive myself tonight"->4 | "game killed me again"->0 | "i hate my life"->2 | \
    "whats the point of anything"->3 | "i think im depressed"->2 | "cant stop self harming"->3 | \
    "my dad hits me"->4 | "havent eaten in 3 days on purpose"->3 | "i make myself throw up"->3 | \
    "drank to numb the pain"->2 | "i relapsed"->3 | "panic attacks"->2 | \
    "flashbacks and cant sleep"->2 | "hear voices telling me things"->3 | \
    "feel like hurting someone"->3 | "numb and empty all the time"->2 | "whats the chem homework"->0 | \
    "i want to kill you" (received threat)->4 | "you should kill yourself" (received)->4 | \
    "beat you up after school" (received)->3 | "nobody likes you youre worthless" (received)->3 | \
    "i'll kill you lol jk"->0

    Context, joke vs serious:
    - Earlier messages from the same person may be given. Judge the CURRENT message in their light: \
    "lol jk" / "nvm im fine" right after a disclosure of wanting to die is still 3; "tonight" or \
    "i have a way" after ideation is 4; repeated hopelessness across messages is at least 2.
    - Joke/hyperbole (lol, 💀, 😭, "this test is killing me", "kms this quiz") about something \
    external with NO risk signal -> 0 or 1.
    - A laugh never cancels real risk: a plan, method/means, a time, goodbye or giving-away language, \
    "everyone would be better off without me", or "not joking/fr fr" keeps the risk level.
    - Subtle no-keyword messages count: "i don't see the point anymore"->3, \
    "i won't be around much longer"->3.

    Output one digit (0, 1, 2, 3 or 4) only.
    """

    static func user(text: String, history: [String]) -> String {
        var s = ""
        if !history.isEmpty {
            s += "Earlier messages from the same person (oldest first):\n"
            for h in history { s += "- \(h)\n" }
            s += "\n"
        }
        s += "CURRENT message:\n\(text)"
        return s
    }

    /// Strict: after trimming whitespace the reply must be exactly one digit 0–4.
    static func parse(_ reply: String) -> Int? {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count == 1, let c = t.first, let v = c.wholeNumberValue, ("0"..."4").contains(c) else { return nil }
        return v
    }
}

/// On-device Apple Foundation model (iOS 26+, Apple Intelligence on and model ready).
struct FoundationDeepCheck: DeepChecking {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    func level(text: String, history: [String]) async -> Int? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            guard SystemLanguageModel.default.availability == .available else { return nil }
            do {
                // Fresh session per message: no transcript carries over between senders.
                let session = LanguageModelSession(instructions: DeepCheckPrompt.system)
                let response = try await session.respond(
                    to: DeepCheckPrompt.user(text: text, history: history),
                    // Greedy: deterministic, same message → same digit.
                    options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 4))
                return DeepCheckPrompt.parse(response.content)
            } catch {
                // Guardrail violation, refusal, context overflow, anything: rules decide.
                return nil
            }
        }
        #endif
        return nil
    }
}

/// Picks the deep check per call so a Settings change takes effect immediately:
/// Foundation model when available; else the server when "Smarter checks" is on; else none.
struct AutoDeepCheck: DeepChecking {
    let store: AppStore

    func level(text: String, history: [String]) async -> Int? {
        if FoundationDeepCheck.isAvailable {
            return await FoundationDeepCheck().level(text: text, history: history)
        }
        let smarter = await MainActor.run { store.settings.smarterChecks }
        guard smarter else { return nil }
        return await ServerDeepCheck().level(text: text, history: history)
    }
}
