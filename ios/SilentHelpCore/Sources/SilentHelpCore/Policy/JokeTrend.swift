import Foundation
import CryptoKit

/// Tracks days on which joke-about-self-harm hits occurred per subject
/// ("self" or a sender name); suggests a check-in at 5 distinct days of the last 7.
public final class JokeTrend: @unchecked Sendable {
    private struct Subject: Codable { var days: [String] = []; var checkedInAt: Date? }

    private let store: URL
    private let now: () -> Date
    private let lock = NSLock()

    public init(store: URL, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    private func dayString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private var readFailed = false

    private func key(_ subject: String) -> String {
        SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// nil on read failure; never write after that.
    private func load() -> [String: Subject]? {
        switch FileStore.read(store) {
        case .missing: return [:]
        case .failed: readFailed = true; return nil
        case .data(let d): return (try? JSONDecoder().decode([String: Subject].self, from: d)) ?? [:]
        }
    }

    private func save(_ m: [String: Subject]) {
        guard let data = try? JSONEncoder().encode(m) else { return }
        FileStore.write(data, to: store)
    }

    /// Day strings for today and the 6 days before it.
    private func lastSeven() -> Set<String> {
        let cal = Calendar.current
        let t = now()
        return Set((0..<7).compactMap { cal.date(byAdding: .day, value: -$0, to: t) }.map(dayString))
    }

    public func record(subject: String) {
        lock.lock(); defer { lock.unlock() }
        guard var m = load() else { return }
        var s = m[key(subject)] ?? Subject()
        let today = dayString(now())
        if !s.days.contains(today) { s.days.append(today) }
        let keep = lastSeven()
        s.days = s.days.filter { keep.contains($0) }
        m[key(subject)] = s
        save(m)
    }

    public func shouldCheckIn(subject: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let s = load()?[key(subject)] else { return false }
        if let c = s.checkedInAt, now().timeIntervalSince(c) < 7 * 86400 { return false }
        let keep = lastSeven()
        return Set(s.days).intersection(keep).count >= 5
    }

    public func markCheckedIn(subject: String) {
        lock.lock(); defer { lock.unlock() }
        guard var m = load() else { return }
        var s = m[key(subject)] ?? Subject()
        s.checkedInAt = now()
        m[key(subject)] = s
        save(m)
    }

    public func purgeAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: store)
    }
}
