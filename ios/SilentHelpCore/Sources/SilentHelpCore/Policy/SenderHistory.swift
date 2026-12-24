import Foundation
import CryptoKit

/// Rolling 24 h per-sender message history plus notification cooldown.
/// One file per sender (name = SHA-256 hex of the sender string).
public final class SenderHistory: @unchecked Sendable {
    private struct Entry: Codable { var text: String; var date: Date; var level: Int? }
    private struct Notified: Codable { var date: Date; var level: Int }
    private struct Store: Codable { var entries: [Entry] = []; var lastNotified: Notified? }

    private let directory: URL
    private let now: () -> Date
    private let lock = NSLock()
    private static let window: TimeInterval = 24 * 3600
    private static let maxStored = 20
    private static let cooldown: TimeInterval = 90

    public init(directory: URL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    private func file(_ sender: String) -> URL {
        let hex = SHA256.hash(data: Data(sender.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hex + ".json")
    }

    private func load(_ sender: String) -> Store {
        guard let data = try? Data(contentsOf: file(sender)),
              var s = try? JSONDecoder().decode(Store.self, from: data) else { return Store() }
        let cutoff = now().addingTimeInterval(-Self.window)
        s.entries.removeAll { $0.date < cutoff }
        return s
    }

    private func save(_ s: Store, _ sender: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(s) else { return }
        #if os(iOS)
        try? data.write(to: file(sender), options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: file(sender), options: [.atomic])
        #endif
    }

    /// Oldest-first; at most the last 8, each cut to 500 characters (/api/chat semantics).
    public func recent(_ sender: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return load(sender).entries.suffix(8).map { String($0.text.prefix(500)) }
    }

    public func append(_ sender: String, text: String) {
        lock.lock(); defer { lock.unlock() }
        var s = load(sender)
        s.entries.append(Entry(text: text, date: now(), level: nil))
        if s.entries.count > Self.maxStored { s.entries.removeFirst(s.entries.count - Self.maxStored) }
        save(s, sender)
    }

    /// False if this sender was notified within 90 s at >= `level`. Records the notification when true.
    public func shouldNotify(_ sender: String, level: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var s = load(sender)
        let t = now()
        if let n = s.lastNotified, t.timeIntervalSince(n.date) < Self.cooldown, n.level >= level {
            return false
        }
        s.lastNotified = Notified(date: t, level: level)
        save(s, sender)
        return true
    }

    public func purgeAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }
}
