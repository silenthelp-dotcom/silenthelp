import Foundation
import SilentHelpCore

/// Runs a message through rules → (optional) deep check → Decision, records the event,
/// tracks joke trends, and notifies. Not actor-isolated: scanning and file I/O run on the
/// caller's executor; every AppStore/Notifier touch hops to the main actor.
final class Analyzer: Sendable {
    @MainActor static let shared: Analyzer = {
        let store = AppStore.shared
        return Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend,
                        deep: AutoDeepCheck(store: store), notifier: Notifier(store: store))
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

    init(store: AppStore, history: SenderHistory, trend: JokeTrend, deep: DeepChecking?, notifier: Notifying,
         deepTimeout: Duration = .seconds(4)) {
        self.store = store
        self.history = history
        self.trend = trend
        self.deep = deep
        self.notifier = notifier
        self.deepTimeout = deepTimeout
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
        return (rules, level, Decision.alert(level: level, tier3: rules.tier3))
    }

    /// A friend's message (Shortcuts automation). Empty/whitespace text → `.none`, nothing stored.
    @discardableResult
    func analyzeIncoming(text: String, sender: String?) async -> Alert {
        guard let text = clean(text) else { return .none }
        let sender = clean(sender)

        let hist = sender.map { history.recent($0) } ?? []
        let (rules, level, base) = await assess(text, history: hist)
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
        let toPost: UUID? = await MainActor.run {
            if let event { store.record(event) }
            guard finalAlert != .none else { return nil }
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
            return post ? item.id : nil
        }
        // Awaited: the intent's perform() must not return before the request reaches the center.
        if let toPost { await notifier.post(finalAlert, sender: sender, itemID: toPost) }
        return finalAlert
    }

    /// The user's own text (keyboard, Check text, voice). Never notifies; the caller shows the result.
    func analyzeSelf(text: String, source: MomentEvent.Source) async -> (ScanResult, Int, Alert) {
        guard let text = clean(text) else {
            return (Detector.scan(""), 0, .none)
        }
        let (rules, level, base) = await assess(text, history: [])
        if rules.isJoke { trend.record(subject: "self") }
        var alert = base
        if alert == .none, trend.shouldCheckIn(subject: "self") {
            alert = .checkIn
            trend.markCheckedIn(subject: "self")
        }
        let event = MomentEvent(id: UUID(), date: Date(), source: source, subject: "self", level: level,
                                category: rules.categories.first, isJoke: rules.isJoke)
        await MainActor.run { store.record(event) }
        return (rules, level, alert)
    }
}
