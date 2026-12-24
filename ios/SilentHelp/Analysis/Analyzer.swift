import Foundation
import SilentHelpCore

/// Runs a message through rules → (optional) deep check → Decision, records the event,
/// tracks joke trends, and notifies. Not actor-isolated: scanning and the deep check run on the
/// caller's executor. Every write (sender history, joke trend, AppStore, Notifier) happens on the
/// main actor after checking `AppStore.wipeGeneration`, so a "Delete everything" that ran while
/// this message was being checked is never undone by it.
final class Analyzer: Sendable {
    @MainActor static let shared: Analyzer = {
        let store = AppStore.shared
        return Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend,
                        deep: AutoDeepCheck(store: store), notifier: Notifier(store: store),
                        duplicateWindow: 15)
    }()

    // Messages with no sender skip history, joke trend and cooldown: unrelated unknown
    // senders must not share context or suppress each other.

    private let store: AppStore
    private let history: SenderHistory
    private let trend: JokeTrend
    private let deep: DeepChecking?
    private let notifier: Notifying
    /// The deep check (on-device model or server) is abandoned after this; the rules' level stands.
    private let deepTimeout: Duration
    /// The same message can arrive twice when a friend's text matches both the friends automation and the
    /// "Message Contains" automation. Only the first run within `duplicateWindow` is analyzed.
    private let recent: RecentMessages

    init(store: AppStore, history: SenderHistory, trend: JokeTrend, deep: DeepChecking?, notifier: Notifying,
         deepTimeout: Duration = .seconds(4), duplicateWindow: TimeInterval = 0,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.history = history
        self.trend = trend
        self.deep = deep
        self.notifier = notifier
        self.deepTimeout = deepTimeout
        self.recent = RecentMessages(window: duplicateWindow, now: now)
    }

    private func clean(_ s: String?) -> String? {
        let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    /// Rules first; the deep check is consulted only when the rules see something (level ≥ 1).
    private func assess(_ text: String, history hist: [String]) async -> (ScanResult, Int, Alert) {
        let rules = Detector.scan(text, history: hist)
        // Skipped for tier-3 / level >= 4: the alert is already urgent. The model may not lower tier-3, and
        // lowering a level-4 result is deliberately not attempted (the safe direction).
        let settled = rules.tier3 || rules.level >= 4
        var model: Int?
        if rules.level >= 1, !settled, let deep {
            model = await Coach.withTimeout(deepTimeout) { await deep.level(text: text, history: hist) }
        }
        let level = Decision.combine(rules: rules, model: model)
        return (rules, level, Decision.alert(level: level, tier3: rules.tier3, isJoke: rules.isJoke))
    }

    /// A friend's message (Shortcuts automation). Empty/whitespace text → `.none`, nothing stored.
    @discardableResult
    func analyzeIncoming(text: String, sender: String?) async -> Alert {
        guard let text = clean(text) else { return .none }
        let sender = clean(sender)
        // Claimed synchronously, before any await, so two simultaneous runs can't both pass.
        // Anonymous messages are never deduplicated: two unknown people can send the same words.
        if let sender, !recent.claim(sender: sender, text: text) { return .none }
        let gen = await MainActor.run { store.wipeGeneration }

        let hist = sender.map { history.recent($0) } ?? []
        let (rules, level, base) = await assess(text, history: hist)
        let written: (alert: Alert, post: UUID?)? = await MainActor.run {
            guard store.wipeGeneration == gen else { return nil }
            return record(text: text, sender: sender, rules: rules, level: level, base: base)
        }
        guard let written else { return .none }  // wiped meanwhile: nothing stored, nothing posted
        // Awaited: the intent's perform() must not return before the request reaches the center.
        if let id = written.post { await post(written.alert, sender: sender, itemID: id, generation: gen) }
        return written.alert
    }

    @MainActor
    private func post(_ alert: Alert, sender: String?, itemID: UUID, generation: Int) async {
        guard store.wipeGeneration == generation else { return }
        await notifier.post(alert, sender: sender, itemID: itemID)
    }

    /// All of analyzeIncoming's writes. Returns the alert and the item id to notify for, if any.
    @MainActor
    private func record(text: String, sender: String?, rules: ScanResult, level: Int, base: Alert) -> (Alert, UUID?) {
        if let sender {
            history.append(sender, text: text)
            if rules.isJoke { trend.record(subject: sender) }
        }

        var alert = base
        if alert == .none, let sender, trend.shouldCheckIn(subject: sender) { alert = .checkIn }

        // Claim once per message, only when there is something to say. Anonymous messages
        // always notify: unrelated unknown senders must not suppress each other.
        let notify: Bool
        if alert == .none { notify = false }
        else if let sender { notify = history.claimNotification(sender, level: level) }
        else { notify = true }
        if notify, alert == .checkIn, let sender { trend.markCheckedIn(subject: sender) }

        // Only concerning (level >= 1) or joking messages are logged, and never with the friend's
        // name: the name lives only on the IncomingItem, which is dropped after 24 h.
        let event = (level >= 1 || rules.isJoke)
            ? MomentEvent(id: UUID(), date: Date(), source: .friend, subject: nil, level: level,
                          category: rules.categories.first, isJoke: rules.isJoke)
            : nil
        let finalAlert = alert
        if let event { store.record(event) }
        guard finalAlert != .none else { return (finalAlert, nil) }
        // Kept 24 h (purgeExpired) for the coaching screen the notification opens.
        // One pending item per sender (R12). Its id is reused so a notification already
        // delivered for this sender opens the live item, and a re-post replaces that
        // notification instead of stacking. Anonymous: always new.
        // An unopened item is merged, never downgraded: a milder follow-up keeps the urgent
        // message, popup and banner. An opened (dismissed) one is replaced.
        let previous = sender.flatMap { s in store.pendingIncoming.values.first { $0.sender == s } }
        if let sender {
            for (id, i) in store.pendingIncoming where i.sender == sender { store.pendingIncoming[id] = nil }
        }
        var item = IncomingItem(id: previous?.id ?? UUID(), sender: sender, text: text, result: rules,
                                level: level, created: Date())
        var post = notify
        if let previous, !previous.dismissed {
            item = IncomingItem.merge(old: previous, new: item)
            // The live item (whose id is the banner identifier) is more severe than this message:
            // a milder banner must not replace it. The existing one still opens the item.
            if IncomingItem.severity(finalAlert, level: level) < IncomingItem.severity(item.alert, level: item.level) {
                post = false
            }
        }
        store.pendingIncoming[item.id] = item
        store.save()
        return (finalAlert, post ? item.id : nil)
    }

    /// The user's own text (keyboard, Check text, voice). Never notifies; the caller shows the result.
    func analyzeSelf(text: String, source: MomentEvent.Source) async -> (ScanResult, Int, Alert) {
        guard let text = clean(text) else {
            return (Detector.scan(""), 0, .none)
        }
        let gen = await MainActor.run { store.wipeGeneration }
        let (rules, level, base) = await assess(text, history: [])
        let alert: Alert = await MainActor.run {
            // Wiped meanwhile: still show this result, but write nothing.
            guard store.wipeGeneration == gen else { return base }
            if rules.isJoke { trend.record(subject: "self") }
            var alert = base
            if alert == .none, trend.shouldCheckIn(subject: "self") {
                alert = .checkIn
                trend.markCheckedIn(subject: "self")
            }
            store.record(MomentEvent(id: UUID(), date: Date(), source: source, subject: "self", level: level,
                                     category: rules.categories.first, isJoke: rules.isJoke))
            return alert
        }
        return (rules, level, alert)
    }
}

/// Remembers recently analyzed (sender, text) pairs for a short window. Thread-safe.
final class RecentMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String: Date] = [:]
    private let window: TimeInterval
    private let now: @Sendable () -> Date

    init(window: TimeInterval, now: @escaping @Sendable () -> Date) {
        self.window = window
        self.now = now
    }

    /// True the first time a pair is seen within the window; false for a duplicate.
    func claim(sender: String?, text: String) -> Bool {
        let key = (sender ?? "") + "\u{1F}" + text
        let t = now()
        return lock.withLock {
            seen = seen.filter { t.timeIntervalSince($0.value) < window }
            if seen[key] != nil { return false }
            seen[key] = t
            return true
        }
    }
}
