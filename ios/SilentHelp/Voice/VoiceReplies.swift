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

/// "Smarter checks": POST `/api/chat` `{message, messages: [{role: user|assistant, content}]}` →
/// `{reply, …}`. Ephemeral session, 10 s timeout, any error → nil.
struct ServerReply: ReplyProviding {
    static let endpoint = URL(string: "https://silenthelp.onrender.com/api/chat")!
    static let timeout: TimeInterval = 10

    private struct Msg: Encodable { let role: String; let content: String }
    private struct Body: Encodable { let message: String; let messages: [Msg] }
    private struct Reply: Decodable { let reply: String? }

    static func body(for messages: [ChatTurn]) -> Data? {
        guard let last = messages.last, last.role == .user else { return nil }
        let history = messages.dropLast().suffix(40).map {
            Msg(role: $0.role == .user ? "user" : "assistant", content: String($0.text.prefix(4000)))
        }
        return try? JSONEncoder().encode(Body(message: String(last.text.prefix(4000)), messages: Array(history)))
    }

    func reply(to messages: [ChatTurn]) async -> String? {
        guard let body = Self.body(for: messages) else { return nil }
        var req = URLRequest(url: Self.endpoint, timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = Self.timeout
        cfg.timeoutIntervalForResource = Self.timeout
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let t = try JSONDecoder().decode(Reply.self, from: data).reply?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty == false) ? t : nil
        } catch { return nil }
    }
}

struct TurnTag: Equatable, Sendable {
    let isJoke: Bool
    let alert: SilentHelpCore.Alert
}

enum VoiceReplies {
    /// Foundation model → server (only with Smarter checks) → guided prompt. Never empty.
    /// An urgent turn that gets no model reply gets the safe line, not a guide prompt.
    static func get(messages: [ChatTurn], guide: Guide, foundation: ReplyProviding?, server: ReplyProviding?,
                    smarterChecks: Bool, urgent: Bool = false) async -> String {
        if let f = foundation, let r = clean(await f.reply(to: messages)) { return r }
        if smarterChecks, let s = server, let r = clean(await s.reply(to: messages)) { return r }
        if urgent { return VoiceChat.safeFallback }
        return await GuidedReplies(guide: guide).reply(to: messages) ?? guide.prompts[0]
    }

    @MainActor
    static func get(messages: [ChatTurn], guide: Guide, urgent: Bool, store: AppStore = .shared) async -> String {
        await get(messages: messages, guide: guide,
                  foundation: FoundationReply.isAvailable ? FoundationReply() : nil,
                  server: ServerReply(), smarterChecks: store.settings.smarterChecks, urgent: urgent)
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
