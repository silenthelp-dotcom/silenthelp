import Foundation
import SilentHelpCore
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ChatTurn: Equatable, Sendable {
    enum Role: Sendable { case user, bot }
    let role: Role
    let text: String
}

/// `nil` means unavailable, refused, errored or empty; `VoiceReplies.get` moves on.
protocol ReplyProviding: Sendable {
    func reply(to messages: [ChatTurn]) async -> String?
}

/// The three fixed guides from static/explore/next/index.html (`scripts`), verbatim.
enum Guide: String, CaseIterable, Identifiable, Sendable {
    case reflect, prepare, plan
    var id: String { rawValue }

    var title: String {
        switch self {
        case .reflect: "Reflect on your day"
        case .prepare: "Prepare for your appointment"
        case .plan: "Review an agreed goal"
        }
    }

    var prompts: [String] {
        switch self {
        case .reflect: [
            "What is one moment from today that you would like to reflect on? You can answer privately to yourself.",
            "What made that moment easier or harder? There is no need to judge your answer.",
            "What is one question you would like to bring to your next conversation with a trusted person?",
        ]
        case .prepare: [
            "Think about one thing you want your therapist to understand about this week.",
            "Which agreed goal felt manageable, and which felt difficult? You can make a note in the report below.",
            "What would you like to ask or adjust at the next appointment?",
        ]
        case .plan: [
            "Choose one goal you already agreed on with your therapist.",
            "Think about when you tried it this week. If you cannot remember, you can mark that day as unknown.",
            "What helped you try the goal, and what got in the way? Your explanation belongs alongside the numbers.",
        ]
        }
    }
}

/// Next prompt of the chosen guide: one prompt per bot turn so far, cycling.
struct GuidedReplies: ReplyProviding {
    let guide: Guide
    func reply(to messages: [ChatTurn]) async -> String? {
        let n = messages.filter { $0.role == .bot }.count
        return guide.prompts[n % guide.prompts.count]
    }
}

enum VoiceChat {
    /// chat.py CHAT_SYSTEM_PROMPT, verbatim.
    static let system = """
    You are SilentHelp, a warm, grounded support companion inside a digital-wellness \
    app for students. You are NOT a therapist and you never claim to be. You are a \
    calm first layer of support.

    How you talk:
    - Brief and human. 1-3 short sentences. No lectures, no bullet lists, no clinical \
      jargon.
    - Validate first, then gently open a door ("that sounds heavy — what's been the \
      hardest part?"). Ask at most one gentle question.
    - Never diagnose, never minimize, never toxically positive ("just cheer up").
    - You are a support layer, not a fix. If someone is in real danger, your job is \
      to steer them toward a trusted person and real help, not to handle it alone.

    Safety:
    - If the message suggests crisis, self-harm, or suicidal intent, respond with calm \
      care and clearly encourage reaching out right now to 988 (call or text) or the \
      Crisis Text Line (text HOME to 741741), and to a trusted adult. Do not be casual \
      about it. The app also surfaces these resources separately — reinforce them.
    """

    /// chat.py `_fallback`, verbatim: used when an urgent turn gets no model reply.
    static let safeFallback = "I'm here with you. I'm having trouble reaching my words right now, but you don't have to carry this alone — if things feel heavy, talking to someone you trust can help. If it's urgent, you can call or text 988 anytime."
}

/// On-device Apple Foundation model, fresh session per reply (iOS 26+, model ready).
struct FoundationReply: ReplyProviding {
    static var isAvailable: Bool { FoundationDeepCheck.isAvailable }

    func reply(to messages: [ChatTurn]) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            guard SystemLanguageModel.default.availability == .available, !messages.isEmpty else { return nil }
            var prompt = "The conversation so far (oldest first):\n"
            for m in messages { prompt += "[\(m.role == .user ? "USER" : "YOU")] \(m.text)\n" }
            prompt += "\nWrite your next reply."
            do {
                let session = LanguageModelSession(instructions: VoiceChat.system)
                let r = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.7, maximumResponseTokens: 120))
                let t = r.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            } catch { return nil }
        }
        #endif
        return nil
    }
}

struct TurnTag: Equatable, Sendable {
    let isJoke: Bool
    let alert: SilentHelpCore.Alert
}

enum VoiceReplies {
    /// On-device Foundation model → guided prompt. Never empty. Nothing leaves the device.
    /// An urgent turn that gets no model reply gets the safe line, not a guide prompt.
    static func get(messages: [ChatTurn], guide: Guide, foundation: ReplyProviding?, urgent: Bool = false) async -> String {
        if let f = foundation, let r = clean(await f.reply(to: messages)) { return r }
        if urgent { return VoiceChat.safeFallback }
        return await GuidedReplies(guide: guide).reply(to: messages) ?? guide.prompts[0]
    }

    static func get(messages: [ChatTurn], guide: Guide, urgent: Bool) async -> String {
        await get(messages: messages, guide: guide,
                  foundation: FoundationReply.isAvailable ? FoundationReply() : nil, urgent: urgent)
    }

    /// Rules result first, deep result second: an urgent rules result is never downgraded;
    /// otherwise the deep (combined) result is authoritative so pill and alert agree.
    static func merge(quick: TurnTag, deep: TurnTag) -> TurnTag {
        TurnTag(isJoke: deep.isJoke, alert: quick.alert == .urgent ? .urgent : deep.alert)
    }

    /// Instant, rules-only tag (no deep check, nothing recorded). `tag` may later upgrade it.
    static func quickTag(_ text: String) -> TurnTag {
        let r = Detector.scan(text, history: [])
        return TurnTag(isJoke: r.isJoke, alert: Decision.alert(level: r.level, tier3: r.tier3, isJoke: r.isJoke))
    }

    /// Records only the result (never the text) via `analyzeSelf(.voice)`.
    static func tag(_ text: String, analyzer: Analyzer) async -> TurnTag {
        let (r, _, alert) = await analyzer.analyzeSelf(text: text, source: .voice)
        return TurnTag(isJoke: r.isJoke, alert: alert)
    }

    private static func clean(_ s: String?) -> String? {
        let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty == false) ? t : nil
    }
}
