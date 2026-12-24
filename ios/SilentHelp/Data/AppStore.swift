import Foundation
import Observation
import UserNotifications
import SilentHelpCore

/// Event log entry. Deliberately has NO text field: raw message text never lands in history.
struct MomentEvent: Codable, Identifiable {
    enum Source: String, Codable { case friend, selfKeyboard, checkText, voice }
    let id: UUID
    let date: Date
    let source: Source
    let subject: String?
    let level: Int
    let category: String?
    let isJoke: Bool
}

extension MomentEvent {
    /// Events are kept this long (purgeExpired).
    static let retention: TimeInterval = 30 * 86400

    /// Dashboard "Friend alerts": friend messages at level >= 2 in the last 7 days.
    static func friendAlerts(_ events: [MomentEvent], now: Date) -> Int {
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        return events.filter { $0.source == .friend && $0.level >= 2 && $0.date >= weekAgo && $0.date <= now }.count
    }
}

/// Style changes wording of gentle alerts only; urgent alerts are never affected.
enum NotifyStyle: String, Codable { case gentle, direct }

struct Settings: Codable {
    var smarterChecks = false
    var notifyStyle: NotifyStyle = .gentle
    var trustedContact: String?
    var lastIntentRun: Date?
    var userName: String?

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        smarterChecks = try c.decodeIfPresent(Bool.self, forKey: .smarterChecks) ?? false
        notifyStyle = (try? c.decodeIfPresent(NotifyStyle.self, forKey: .notifyStyle)) ?? .gentle
        trustedContact = try c.decodeIfPresent(String.self, forKey: .trustedContact)
        lastIntentRun = try c.decodeIfPresent(Date.self, forKey: .lastIntentRun)
        userName = try c.decodeIfPresent(String.self, forKey: .userName)
    }
}

/// `text` is the only raw message text in the store. It is blanked by `closeIncoming`
/// and the whole item is dropped by `purgeExpired` after 24 h.
struct IncomingItem: Codable {
    let id: UUID
    let sender: String?
    var text: String
    var result: ScanResult
    let level: Int
    let created: Date
    var dismissed: Bool = false

    init(id: UUID, sender: String?, text: String, result: ScanResult, level: Int, created: Date, dismissed: Bool = false) {
        self.id = id; self.sender = sender; self.text = text; self.result = result
        self.level = level; self.created = created; self.dismissed = dismissed
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sender = try c.decodeIfPresent(String.self, forKey: .sender)
        text = try c.decode(String.self, forKey: .text)
        result = try c.decode(ScanResult.self, forKey: .result)
        level = try c.decode(Int.self, forKey: .level)
        created = try c.decode(Date.self, forKey: .created)
        dismissed = try c.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
    }

    var alert: Alert { Decision.alert(level: level, tier3: result.tier3, isJoke: result.isJoke) }

    /// Severity order for keeping the right message: urgent > gentle > check-in > none, then level.
    static func severity(_ alert: Alert, level: Int) -> (Int, Int) {
        let rank: Int
        switch alert {
        case .urgent: rank = 3
        case .gentle: rank = 2
        case .checkIn: rank = 1
        case .none: rank = 0
        }
        return (rank, level)
    }

    /// A newer message from the same sender while `old` is still unopened (R12: one item per sender,
    /// id reused). Never downgrades: level = max, tier3 = either, and the more severe message's text,
    /// hits and `created` are kept (ties go to the newer message).
    static func merge(old: IncomingItem, new: IncomingItem) -> IncomingItem {
        let newWins = severity(new.alert, level: new.level) >= severity(old.alert, level: old.level)
        let kept = newWins ? new : old
        let r = kept.result
        let result = ScanResult(level: r.level, tier3: old.result.tier3 || new.result.tier3, matched: r.matched,
                                categories: r.categories, hits: r.hits, isJoke: r.isJoke,
                                realRiskSignal: r.realRiskSignal || old.result.realRiskSignal || new.result.realRiskSignal,
                                riskSignals: r.riskSignals, seriousMarker: r.seriousMarker)
        return IncomingItem(id: old.id, sender: old.sender, text: kept.text, result: result,
                            level: max(old.level, new.level), created: kept.created)
    }

    /// Dashboard "missed alerts": unopened items, urgent first, then gentle / check-in, newest first.
    static func missed(_ items: [IncomingItem]) -> [IncomingItem] {
        items.filter { !$0.dismissed }.sorted {
            let a = severity($0.alert, level: 0).0, b = severity($1.alert, level: 0).0
            return a != b ? a > b : $0.created > $1.created
        }
    }

    /// Result with `hits` removed: Hit.phrase is matched raw text.
    static func stripped(_ r: ScanResult) -> ScanResult {
        ScanResult(level: r.level, tier3: r.tier3, matched: r.matched, categories: r.categories,
                   hits: [], isJoke: r.isJoke, realRiskSignal: r.realRiskSignal)
    }
}

/// Concurrency: `@MainActor`. The App Intent (Task 9) runs off-main and must hop with
/// `await MainActor.run { AppStore.shared.record(...) }`. This keeps all mutation on one
/// executor, so there are no data races on the observable state or the file writes.
@MainActor
@Observable
final class AppStore {
    static let shared: AppStore = {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else {
            fatalError("Application Support directory unavailable")
        }
        return AppStore(baseDirectory: base.appendingPathComponent("SilentHelp", isDirectory: true))
    }()

    var settings = Settings()
    var events: [MomentEvent] = []
    var weekly: WeeklyPlan
    var pendingIncoming: [UUID: IncomingItem] = [:]
    /// Last 7 imported wearable days (numbers only), oldest first.
    var wearables: [DaySummary] = []

    @ObservationIgnored let senderHistory: SenderHistory
    @ObservationIgnored let jokeTrend: JokeTrend
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let now: () -> Date
    /// Set when the store file existed but could not be read (transient I/O error);
    /// saving is then disabled until a reload succeeds, so it is never overwritten with empty state.
    @ObservationIgnored private var readFailed = false
    /// Short reason, no content. Non-nil while the store is unreadable, was reset after
    /// corruption, or a write failed.
    private(set) var loadError: String?
    /// Encoded settings/weekly at the moment a read failed, to detect in-memory changes during the outage.
    @ObservationIgnored private var outageBaseline: (settings: Data, weekly: Data)?
    @ObservationIgnored private var loadErrorIsQuarantine = false
    /// Bumped by `wipeEverything`. Analyzer captures it before checking a message and writes
    /// nothing if it changed meanwhile (Delete everything must not be undone by an in-flight check).
    @ObservationIgnored private(set) var wipeGeneration = 0

    private struct Snapshot: Codable {
        var settings: Settings
        var events: [MomentEvent]
        var weekly: WeeklyPlan
        var pendingIncoming: [IncomingItem]
        var wearables: [DaySummary]

        init(settings: Settings, events: [MomentEvent], weekly: WeeklyPlan, pendingIncoming: [IncomingItem], wearables: [DaySummary]) {
            self.settings = settings; self.events = events; self.weekly = weekly
            self.pendingIncoming = pendingIncoming; self.wearables = wearables
        }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            settings = try c.decode(Settings.self, forKey: .settings)
            events = try c.decode([MomentEvent].self, forKey: .events)
            weekly = try c.decode(WeeklyPlan.self, forKey: .weekly)
            pendingIncoming = try c.decode([IncomingItem].self, forKey: .pendingIncoming)
            wearables = try c.decodeIfPresent([DaySummary].self, forKey: .wearables) ?? []
        }
    }

    init(baseDirectory: URL, now: @escaping () -> Date = Date.init) {
        self.now = now
        storeURL = baseDirectory.appendingPathComponent("store.json")
        senderHistory = SenderHistory(directory: baseDirectory.appendingPathComponent("senders", isDirectory: true), now: now)
        jokeTrend = JokeTrend(store: baseDirectory.appendingPathComponent("jokes.json"), now: now)
        weekly = .empty(now: now())
        load()
        senderHistory.sweep()
        purgeExpired()
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { readFailed = false; return }
        let data: Data
        do { data = try Data(contentsOf: storeURL) } catch {
            if !readFailed { outageBaseline = (enc(settings), enc(weekly)) }
            readFailed = true; loadErrorIsQuarantine = false; loadError = "Could not read saved data (it may be locked)."; return
        }
        let recovering = readFailed
        readFailed = false
        do {
            let s = try JSONDecoder().decode(Snapshot.self, from: data)
            let disk = Dictionary(s.pendingIncoming.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            if recovering {
                // Merge what was recorded in memory during the outage with what is on disk.
                var byId = Dictionary(s.events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for e in events { byId[e.id] = e }
                events = byId.values.sorted { $0.date < $1.date }
                pendingIncoming = disk.merging(pendingIncoming) { _, mem in mem }
                if let b = outageBaseline {
                    if enc(settings) == b.settings { settings = s.settings }
                    if enc(weekly) == b.weekly { weekly = s.weekly }
                    if wearables.isEmpty { wearables = s.wearables }
                } else { settings = s.settings; weekly = s.weekly; if wearables.isEmpty { wearables = s.wearables } }
                outageBaseline = nil
            } else {
                settings = s.settings; events = s.events; weekly = s.weekly; wearables = s.wearables
                pendingIncoming = disk
            }
            weekly.normalize()
            loadError = nil; loadErrorIsQuarantine = false
        } catch {
            quarantineCorrupt()
        }
    }

    /// Renames an undecodable store aside (still protected, excluded from backup) and starts fresh.
    private func quarantineCorrupt() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let dest = storeURL.deletingLastPathComponent()
            .appendingPathComponent("store.corrupt-\(f.string(from: now()))-\(UUID().uuidString.prefix(6)).json")
        if (try? FileManager.default.moveItem(at: storeURL, to: dest)) != nil {
            applyFileAttributes(dest)
            loadError = "Saved data was damaged and was set aside; starting fresh."; loadErrorIsQuarantine = true
        } else {
            readFailed = true  // cannot safely replace it
            loadError = "Saved data is damaged and could not be set aside."
        }
    }

    private func enc<T: Encodable>(_ v: T) -> Data { (try? { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return try e.encode(v) }()) ?? Data() }

    private func applyFileAttributes(_ url: URL) {
        var u = url
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    /// Retries a failed read. Call on foreground.
    func reloadIfNeeded() {
        guard readFailed else { return }
        load()
    }

    /// Starts a new care week when `now` is past the stored week (goals kept, marks and note reset)
    /// and persists it. Called at launch and on foreground so every reader sees the current week.
    func rollWeekIfNeeded() {
        let next = weekly.rolledOver(now: now())
        guard next.weekStart != weekly.weekStart else { return }
        weekly = next
        save()
    }

    func save() {
        if readFailed { load() }
        guard !readFailed else { return }
        let snap = Snapshot(settings: settings, events: events, weekly: weekly,
                            pendingIncoming: Array(pendingIncoming.values), wearables: wearables)
        guard let data = try? JSONEncoder().encode(snap) else { loadError = "Could not save."; return }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        // UntilFirstUserAuthentication: the Message automation runs while the phone is locked.
        let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let opts: Data.WritingOptions = [.atomic]
        #endif
        do { try data.write(to: storeURL, options: opts) } catch { loadError = "Could not save."; return }
        applyFileAttributes(storeURL)
        if !loadErrorIsQuarantine { loadError = nil }
    }

    func record(_ e: MomentEvent) {
        events.append(e)
        save()
    }

    /// Drops incoming items older than 24 h (text included) and events older than 30 days.
    func purgeExpired() {
        let cutoff = now().addingTimeInterval(-24 * 3600)
        let before = pendingIncoming.count
        pendingIncoming = pendingIncoming.filter { $0.value.created >= cutoff }
        var changed = pendingIncoming.count != before  // whole item (text and hits) is dropped
        let eventCutoff = now().addingTimeInterval(-MomentEvent.retention)
        let eventsBefore = events.count
        events.removeAll { $0.date < eventCutoff }
        if events.count != eventsBefore { changed = true }
        if changed { save() }
    }

    /// Opened-and-closed: blanks the raw text but keeps the item with `dismissed = true`
    /// (persisted) so the UI doesn't re-surface it; `purgeExpired` removes it at 24 h.
    func closeIncoming(_ id: UUID) {
        guard var i = pendingIncoming[id] else { return }
        i.text = ""
        i.dismissed = true
        i.result = IncomingItem.stripped(i.result)
        pendingIncoming[id] = i
        save()
    }

    /// The urgent popup was dismissed: persisted on the item so it stays dismissed after relaunch.
    /// The message text stays readable until `closeIncoming`.
    func dismissPopup(_ id: UUID) {
        guard var i = pendingIncoming[id], !i.dismissed else { return }
        i.dismissed = true
        pendingIncoming[id] = i
        save()
    }

    /// Deletes everything on device: this store, sender history, joke trend.
    func wipeEverything() {
        wipeGeneration += 1
        settings = Settings(); events = []; weekly = .empty(now: now()); pendingIncoming = [:]; wearables = []
        try? FileManager.default.removeItem(at: storeURL)
        let dir = storeURL.deletingLastPathComponent()
        for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where u.lastPathComponent.hasPrefix("store.corrupt-") {
            try? FileManager.default.removeItem(at: u)
        }
        readFailed = false; loadError = nil
        senderHistory.purgeAll()
        jokeTrend.purgeAll()
        // Delivered banners hold friend names; setup is shown again after a wipe.
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        UserDefaults.standard.set(false, forKey: "setupSeen")
    }
}
