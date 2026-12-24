import Foundation
import Observation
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

enum NotifyStyle: String, Codable { case gentle, direct, silent }

struct Settings: Codable {
    var smarterChecks = false
    var notifyStyle: NotifyStyle = .gentle
    var trustedContact: String?
    var lastIntentRun: Date?
    var userName: String?
}

/// `text` is the only raw message text in the store. It is blanked by `closeIncoming`
/// and the whole item is dropped by `purgeExpired` after 24 h.
struct IncomingItem: Codable {
    let id: UUID
    let sender: String?
    var text: String
    let result: ScanResult
    let level: Int
    let created: Date
    var dismissed: Bool = false
}

/// Concurrency: `@MainActor`. The App Intent (Task 9) runs off-main and must hop with
/// `await MainActor.run { AppStore.shared.record(...) }`. This keeps all mutation on one
/// executor, so there are no data races on the observable state or the file writes.
@MainActor
@Observable
final class AppStore {
    static let shared: AppStore = {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return AppStore(baseDirectory: base.appendingPathComponent("SilentHelp", isDirectory: true))
    }()

    var settings = Settings()
    var events: [MomentEvent] = []
    var weekly: WeeklyPlan
    var pendingIncoming: [UUID: IncomingItem] = [:]

    @ObservationIgnored let senderHistory: SenderHistory
    @ObservationIgnored let jokeTrend: JokeTrend
    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private let now: () -> Date
    /// Set when the store file existed but could not be read; saving is then disabled
    /// so a locked/unreadable file is never overwritten with an empty state.
    @ObservationIgnored private var readFailed = false

    private struct Snapshot: Codable {
        var settings: Settings
        var events: [MomentEvent]
        var weekly: WeeklyPlan
        var pendingIncoming: [IncomingItem]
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
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        guard let data = try? Data(contentsOf: storeURL) else { readFailed = true; return }
        guard let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { readFailed = true; return }
        settings = s.settings; events = s.events; weekly = s.weekly
        pendingIncoming = Dictionary(uniqueKeysWithValues: s.pendingIncoming.map { ($0.id, $0) })
    }

    func save() {
        guard !readFailed else { return }
        let snap = Snapshot(settings: settings, events: events, weekly: weekly,
                            pendingIncoming: Array(pendingIncoming.values))
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        // UntilFirstUserAuthentication: the Message automation runs while the phone is locked.
        let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let opts: Data.WritingOptions = [.atomic]
        #endif
        guard (try? data.write(to: storeURL, options: opts)) != nil else { return }
        var u = storeURL
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
    }

    func record(_ e: MomentEvent) {
        events.append(e)
        save()
    }

    /// Drops incoming items older than 24 h (text included).
    func purgeExpired() {
        let cutoff = now().addingTimeInterval(-24 * 3600)
        let before = pendingIncoming.count
        pendingIncoming = pendingIncoming.filter { $0.value.created >= cutoff }
        if pendingIncoming.count != before { save() }
    }

    /// Opened-and-closed: blanks the raw text but keeps the item with `dismissed = true`
    /// (persisted) so the UI doesn't re-surface it; `purgeExpired` removes it at 24 h.
    func closeIncoming(_ id: UUID) {
        guard var i = pendingIncoming[id] else { return }
        i.text = ""
        i.dismissed = true
        pendingIncoming[id] = i
        save()
    }

    /// Deletes everything on device: this store, sender history, joke trend.
    func wipeEverything() {
        settings = Settings(); events = []; weekly = .empty(now: now()); pendingIncoming = [:]
        try? FileManager.default.removeItem(at: storeURL)
        readFailed = false
        senderHistory.purgeAll()
        jokeTrend.purgeAll()
    }
}
