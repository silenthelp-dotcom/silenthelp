import Foundation

/// Shared file helpers for the on-device stores.
enum FileStore {
    enum ReadResult { case missing, failed, data(Data) }

    static func read(_ url: URL) -> ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do { return .data(try Data(contentsOf: url)) } catch { return .failed }
    }

    /// Atomic write, encrypted at rest until first unlock (the Message automation
    /// fires while the phone is locked), excluded from backups.
    static func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        #if os(iOS)
        let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let opts: Data.WritingOptions = [.atomic]
        #endif
        guard (try? data.write(to: url, options: opts)) != nil else { return }
        var u = url
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
    }
}
