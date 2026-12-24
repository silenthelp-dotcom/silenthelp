import Foundation
import CryptoKit

/// Rolling 24 h per-sender message history plus notification cooldown.
/// One file per sender (name = SHA-256 hex of the sender string).
public final class SenderHistory: @unchecked Sendable {
    private struct Entry: Codable { var text: String; var date: Date }
    private struct Notified: Codable { var date: Date; var level: Int }
    private struct Store: Codable { var entries: [Entry] = []; var lastNotified: Notified? }

    private let directory: URL
    private let now: () -> Date
    private let lock = NSLock()
    private var _lastReadFailed = false
    private static let window: TimeInterval = 24 * 3600
    private static let maxStored = 20
    private static let cooldown: TimeInterval = 90

    public init(directory: URL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    /// Sticky: true once any read hit an I/O error (e.g. protected data
    /// unavailable), until `resetReadFailure()`. Nothing is written after a failed read.
    public var lastReadFailed: Bool {
        lock.lock(); defer { lock.unlock() }
        return _lastReadFailed
    }

    public func resetReadFailure() {
        lock.lock(); defer { lock.unlock() }
        _lastReadFailed = false
    }

    private func file(_ sender: String) -> URL {
        let hex = SHA256.hash(data: Data(sender.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hex + ".json")
    }

    private func prune(_ s: Store) -> Store {
        var s = s
        let t = now()
        s.entries.removeAll { $0.date < t.addingTimeInterval(-Self.window) }
        if let n = s.lastNotified, t.timeIntervalSince(n.date) >= Self.cooldown { s.lastNotified = nil }
        return s
    }

    /// nil on read failure (flag set); empty store when the file is missing.
    private func load(_ url: URL) -> Store? {
        switch FileStore.read(url) {
        case .missing: return Store()
        case .failed: _lastReadFailed = true; return nil
        case .data(let d):
            return (try? JSONDecoder().decode(Store.self, from: d)) ?? Store()
        }
    }

    private func save(_ s: Store, to url: URL) {
        let s = prune(s)
        if s.entries.isEmpty && s.lastNotified == nil {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(s) else { return }
        FileStore.write(data, to: url)
    }

    /// Oldest-first; at most the last 8, each cut to 500 characters (/api/chat semantics).
    public func recent(_ sender: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let s = load(file(sender)) else { return [] }
        return prune(s).entries.suffix(8).map(\.text)
    }

    public func append(_ sender: String, text: String) {
        lock.lock(); defer { lock.unlock() }
        let url = file(sender)
        if var s = load(url) {
            s.entries.append(Entry(text: String(text.prefix(500)), date: now()))
            s = prune(s)
            if s.entries.count > Self.maxStored { s.entries.removeFirst(s.entries.count - Self.maxStored) }
            save(s, to: url)
        }
        sweepLocked()
    }

    /// Records the claim when it returns true; call once per message.
    /// False if this sender was notified within 90 s at >= `level`.
    public func claimNotification(_ sender: String, level: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let url = file(sender)
        // Fail open: an unreadable file must not suppress a possible crisis notification.
        guard var s = load(url) else { return true }
        let t = now()
        if let n = s.lastNotified, t.timeIntervalSince(n.date) < Self.cooldown, n.level >= level {
            return false
        }
        s.lastNotified = Notified(date: t, level: level)
        save(s, to: url)
        return true
    }

    /// Rewrites or deletes every sender file with expired data. Call at launch.
    public func sweep() {
        lock.lock(); defer { lock.unlock() }
        sweepLocked()
    }

    private func sweepLocked() {
        for url in senderFiles() {
            guard case .data(let d) = FileStore.read(url) else { continue }
            guard let s = try? JSONDecoder().decode(Store.self, from: d) else {
                continue
            }
            let p = prune(s)
            if p.entries.count != s.entries.count || (p.lastNotified == nil) != (s.lastNotified == nil) {
                save(p, to: url)
            }
        }
    }

    private func senderFiles() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return all.filter {
            let n = $0.deletingPathExtension().lastPathComponent
            return $0.pathExtension == "json" && n.count == 64 && n.allSatisfy(\.isHexDigit)
        }
    }

    /// Deletes only the sender files this class created.
    public func purgeAll() {
        lock.lock(); defer { lock.unlock() }
        for url in senderFiles() { try? FileManager.default.removeItem(at: url) }
    }
}
