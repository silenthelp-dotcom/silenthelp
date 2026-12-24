import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Help-a-Friend coaching for the user's next reply to a struggling friend.
struct Coaching: Codable, Equatable, Sendable {
    /// 2–3 ready-to-send replies.
    let replies: [String]
    let avoid: [String]
    let danger: Bool
    let escalationReason: String?
}

/// `nil` means unavailable, refused, errored or unusable; `Coach.get` moves on.
protocol CoachProviding: Sendable {
    func coach(friend: [String], mine: [String]) async -> Coaching?
}

enum Coach {
    static let resources = "988 (call or text) or text HOME to 741741"

    /// helper.py `_fallback` guidance, verbatim. Shown under the replies when coaching is the fallback.
    static let guidance = "Lead by validating them and asking if they're safe. Stay calm — you don't have to fix it, just be there and keep them talking."

    /// helper.py `_fallback`, ported: its reply first (verbatim), then two more in the same voice.
    /// Always carries 988 / 741741; at level ≥ 3 it is an escalation.
    static func fallback(level: Int, urgent: Bool = false) -> Coaching {
        let replies = [
            "Hey, I'm really glad you told me. That sounds so heavy and you're not alone in it. Are you safe right now?",
            "I'm here and I'm not going anywhere. Do you want to talk about what's been going on?",
            "Have you been able to tell anyone else about this? I can help you figure out who, if you want.",
        ]
        var avoid = [
            "Don't promise to keep it secret if they're in danger.",
            "Don't argue, minimize, or tell them to just cheer up.",
        ]
        if level >= 3 || urgent {
            return Coaching(replies: replies, avoid: avoid, danger: true,
                            escalationReason: "This sounds like more than one friend can carry. Loop in a trusted adult now, and if they might be in danger, reach \(resources) — telling someone is being a good friend, not betraying them.")
        }
        avoid.append("Don't wait it out if it gets worse — \(resources), any time.")
        return Coaching(replies: replies, avoid: avoid, danger: false, escalationReason: nil)
    }

    /// Cleans a provider answer; nil if it has no usable reply. At level ≥ 3 or an urgent alert
    /// danger is forced on and the escalation always names 988 / 741741, whatever the provider said.
    static func finalize(_ c: Coaching?, level: Int, urgent: Bool = false) -> Coaching? {
        guard let c else { return nil }
        let replies = c.replies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !replies.isEmpty else { return nil }
        let avoid = c.avoid.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let danger = c.danger || level >= 3 || urgent
        var reason = c.escalationReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        if reason?.isEmpty == true { reason = nil }
        if danger {
            let base = reason ?? "This sounds serious — loop in a trusted adult now."
            reason = base.contains("988") ? base : "\(base) If they might be in danger: \(resources)."
        }
        return Coaching(replies: Array(replies.prefix(3)), avoid: avoid, danger: danger, escalationReason: reason)
    }

    /// Foundation model → server (only if Smarter checks is on) → fallback. Never nil.
    static func get(friend: [String], mine: [String], level: Int,
                    urgent: Bool = false,
                    foundation: CoachProviding?, server: CoachProviding?, smarterChecks: Bool,
                    foundationTimeout: Duration = .seconds(20)) async -> Coaching {
        if let f = foundation,
           let c = finalize(await withTimeout(foundationTimeout, { await f.coach(friend: friend, mine: mine) }),
                            level: level, urgent: urgent) {
            return c
        }
        if smarterChecks, let s = server,
           let c = finalize(await s.coach(friend: friend, mine: mine), level: level, urgent: urgent) { return c }
        return fallback(level: level, urgent: urgent)
    }

    /// nil if `work` hasn't finished within `limit` (the work is cancelled).
    static func withTimeout(_ limit: Duration, _ work: @escaping @Sendable () async -> Coaching?) async -> Coaching? {
        await withTaskGroup(of: Coaching?.self) { g in
            g.addTask { await work() }
            g.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
    }

    /// App wiring: Foundation model when available, server per the user's setting.
    @MainActor
    static func get(friend: [String], mine: [String] = [], level: Int, urgent: Bool = false,
                    store: AppStore = .shared) async -> Coaching {
        await get(friend: friend, mine: mine, level: level, urgent: urgent,
                  foundation: FoundationCoach.isAvailable ? FoundationCoach() : nil,
                  server: ServerCoach(), smarterChecks: store.settings.smarterChecks)
    }

    /// Interleaves the friend's and the user's messages (friend first), oldest first.
    static func transcript(friend: [String], mine: [String]) -> [(role: String, content: String)] {
        var out: [(String, String)] = []
        for i in 0..<max(friend.count, mine.count) {
            if i < friend.count { out.append(("friend", friend[i])) }
            if i < mine.count { out.append(("user", mine[i])) }
        }
        return out
    }
}

enum CoachPrompt {
    /// helper.py HELPER_SYSTEM_PROMPT, verbatim except the output-format paragraphs: the JSON
    /// shape is replaced by guided generation into `GeneratedCoaching` (2–3 replies + things to avoid).
    static let system = """
    You are SilentHelp's "Help a Friend" coach. The person talking to you is a \
    student whose FRIEND is going through something hard. You are NOT talking to the \
    friend — you are coaching the student on how to support their friend. You are \
    not a therapist and never claim to be.

    You are given the conversation so far: messages the FRIEND sent (role "friend") \
    and messages the student already sent to the friend (role "user"). Coach the \
    student on their NEXT reply to the friend.

    Fill in:
    - replies: 2-3 short, warm, ready-to-send messages the student can copy and send to their friend \
    (1-3 sentences each, sound like a caring teenager, not a counselor)
    - avoid: 1-3 short things the student should NOT say or do right now
    - danger: "none" | "watch" | "escalate"
    - escalationReason: if danger is "escalate", one sentence on why it's time to loop in a trusted adult; else empty

    How to coach:
    - The suggested "reply" should VALIDATE the friend first ("that sounds really \
      heavy, i'm glad you told me"), stay calm, and gently keep the door open. Never \
      panic, never lecture, never toxic positivity ("just cheer up").
    - Ask gentle questions that keep the friend talking and check if they're safe \
      ("are you safe right now?", "have you been able to tell anyone?").
    - Match the tone of a supportive friend texting, not a hotline script.

    Read tone and context BEFORE deciding anything:
    - Casual hyperbole and jokes are NOT distress. "this test is killing me lol", \
      "i'm dying 😂", "ugh this homework is the end of me haha" are normal venting \
      or humor — respond casually and warmly like a friend ("lmao same, that test \
      was brutal — you got this"), set danger to "none", and do NOT ask if they're \
      safe or mention getting help. Treating a joke as a crisis makes the student \
      look alarmist and pushes the friend away.
    - Only read genuine distress when the words AND tone actually point to it — a \
      sincere "i don't see the point anymore", "everyone would be better off \
      without me", not a punchline with "lol"/"haha"/"😂".

    Danger levels:
    - "none": the friend is joking, venting, or sad but not in danger — keep it \
      light or supportive to match their tone.
    - "watch": worrying signs (hopelessness, self-harm hints) — the reply should \
      gently ask if they're safe and whether they've told a trusted adult.
    - "escalate": set this when, ACROSS THE CONVERSATION (not just one message), the \
      friend keeps expressing wanting to die, a plan, or active danger EVEN AFTER the \
      student has tried to support them. This means friend-support alone isn't enough. \
      In "replies", still give caring messages, but in "escalationReason" \
      make clear the student should now involve a trusted adult and 988, and WHY: a \
      friend in real danger needs more help than one person can give, and telling an \
      adult is being a good friend, not betraying them.
    """

    /// helper.py's transcript labels: "[FRIEND] …" / "[STUDENT (me)] …".
    static func user(friend: [String], mine: [String]) -> String {
        var s = "The conversation so far (oldest first):\n"
        for m in Coach.transcript(friend: friend, mine: mine) {
            s += "[\(m.role == "friend" ? "FRIEND" : "STUDENT (me)")] \(m.content)\n"
        }
        s += "\nCoach my NEXT reply to my friend."
        return s
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct GeneratedCoaching {
    @Guide(description: "2-3 short, warm, ready-to-send replies the student can copy to their friend", .count(2...3))
    var replies: [String]
    @Guide(description: "1-3 short sentences, each starting with \"Don't\", on what the student should not say or do right now", .count(1...3))
    var avoid: [String]
    @Guide(description: "How worried to be", .anyOf(["none", "watch", "escalate"]))
    var danger: String
    @Guide(description: "If danger is escalate, one sentence on why to loop in a trusted adult; else empty")
    var escalationReason: String
}
#endif

/// On-device Apple Foundation model with guided generation (iOS 26+, model ready).
struct FoundationCoach: CoachProviding {
    static var isAvailable: Bool { FoundationDeepCheck.isAvailable }

    func coach(friend: [String], mine: [String]) async -> Coaching? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            guard SystemLanguageModel.default.availability == .available else { return nil }
            do {
                let session = LanguageModelSession(instructions: CoachPrompt.system)
                let r = try await session.respond(to: CoachPrompt.user(friend: friend, mine: mine),
                                                  generating: GeneratedCoaching.self,
                                                  options: GenerationOptions(temperature: 0.6, maximumResponseTokens: 500))
                let g = r.content
                let reason = g.escalationReason.trimmingCharacters(in: .whitespacesAndNewlines)
                return Coaching(replies: g.replies, avoid: g.avoid, danger: g.danger == "escalate",
                                escalationReason: reason.isEmpty ? nil : reason)
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }
}

/// "Smarter checks": POST `/api/helper` `{"messages": [{"role": "friend"|"user", "content": …}]}` →
/// `{reply, guidance, danger: none|watch|escalate, escalation_reason}`. One reply comes back; the
/// fallback's "avoid" list is used alongside it. Any error or the 8 s timeout → nil.
struct ServerCoach: CoachProviding {
    static let endpoint = URL(string: "https://silenthelp.onrender.com/api/helper")!
    static let timeout: TimeInterval = 8

    private struct Msg: Encodable { let role: String; let content: String }
    private struct Body: Encodable { let messages: [Msg] }
    struct Reply: Decodable {
        let reply: String?
        let guidance: String?
        let danger: String?
        let escalation_reason: String?
    }

    static func map(_ r: Reply) -> Coaching? {
        guard let reply = r.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty else { return nil }
        let escalate = r.danger == "escalate"
        let reason = r.escalation_reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Coaching(replies: [reply], avoid: Coach.fallback(level: 0).avoid.prefix(2).map { $0 },
                        danger: escalate,
                        escalationReason: escalate ? ((reason?.isEmpty == false) ? reason : r.guidance) : nil)
    }

    func coach(friend: [String], mine: [String]) async -> Coaching? {
        let msgs = Coach.transcript(friend: friend, mine: mine).map { Msg(role: $0.role, content: String($0.content.prefix(4000))) }
        guard !msgs.isEmpty, let body = try? JSONEncoder().encode(Body(messages: msgs)) else { return nil }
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
            return Self.map(try JSONDecoder().decode(Reply.self, from: data))
        } catch {
            return nil
        }
    }
}
