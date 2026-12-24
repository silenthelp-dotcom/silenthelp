import XCTest
import SilentHelpCore
@testable import SilentHelp

@MainActor
final class AppStoreTests: XCTestCase {
    var base: URL!
    var clock: Date!

    override func setUp() {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
        clock = Date(timeIntervalSince1970: 1_800_000_000)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    func makeStore() -> AppStore { AppStore(baseDirectory: base, now: { [unowned self] in self.clock }) }

    func result(_ level: Int = 2) -> ScanResult {
        ScanResult(level: level, tier3: level == 4, matched: true, categories: ["x"], hits: [],
                   isJoke: false, realRiskSignal: false)
    }

    func item(_ text: String, at date: Date) -> IncomingItem {
        IncomingItem(id: UUID(), sender: "Sam", text: text, result: result(), level: 2, created: date)
    }

    func testEventHasNoTextField() throws {
        let e = MomentEvent(id: UUID(), date: clock, source: .friend, subject: "Sam", level: 3, category: "c", isJoke: false)
        let json = String(data: try JSONEncoder().encode(e), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"text\""))
    }

    func testIncomingPurgedAfter24h() {
        let s = makeStore()
        let old = item("old secret", at: clock.addingTimeInterval(-25 * 3600))
        let fresh = item("fresh", at: clock.addingTimeInterval(-3600))
        s.pendingIncoming[old.id] = old
        s.pendingIncoming[fresh.id] = fresh
        s.purgeExpired()
        XCTAssertNil(s.pendingIncoming[old.id])
        XCTAssertEqual(s.pendingIncoming[fresh.id]?.text, "fresh")
    }

    func testCloseIncomingPurgesTextKeepsDismissed() {
        let s = makeStore()
        let i = item("secret", at: clock)
        s.pendingIncoming[i.id] = i
        s.closeIncoming(i.id)
        XCTAssertEqual(s.pendingIncoming[i.id]?.text, "")
        XCTAssertEqual(s.pendingIncoming[i.id]?.dismissed, true)
        let raw = try! String(contentsOf: base.appendingPathComponent("store.json"), encoding: .utf8)
        XCTAssertFalse(raw.contains("secret"))
    }

    func testPersistsAcrossInstances() {
        let s = makeStore()
        s.record(MomentEvent(id: UUID(), date: clock, source: .voice, subject: nil, level: 1, category: nil, isJoke: false))
        s.settings.userName = "A"; s.save()
        let s2 = makeStore()
        XCTAssertEqual(s2.events.count, 1)
        XCTAssertEqual(s2.settings.userName, "A")
    }

    func testTransientReadFailureNeverOverwritesThenRecovers() throws {
        let url = base.appendingPathComponent("store.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let s = makeStore()
        XCTAssertNotNil(s.loadError)
        let memEvent = MomentEvent(id: UUID(), date: clock, source: .voice, subject: nil, level: 1, category: nil, isJoke: false)
        s.record(memEvent)
        s.settings.userName = "Mem"
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        // Recovery: file becomes readable with its own event + weekly note.
        try FileManager.default.removeItem(at: url)
        let diskEvent = MomentEvent(id: UUID(), date: clock.addingTimeInterval(-60), source: .friend, subject: "Sam", level: 2, category: nil, isJoke: false)
        let other = makeStore(); other.record(diskEvent); other.settings.userName = "Disk"; other.weekly.note = "disk note"; other.save()
        s.reloadIfNeeded()
        XCTAssertNil(s.loadError)
        XCTAssertEqual(Set(s.events.map(\.id)), [memEvent.id, diskEvent.id])
        XCTAssertEqual(s.events.first?.id, diskEvent.id)
        XCTAssertEqual(s.settings.userName, "Mem")
        XCTAssertEqual(s.weekly.note, "disk note")
        s.save()
        XCTAssertEqual(makeStore().events.count, 2)
    }

    func testCorruptStoreIsQuarantinedAndWiped() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: base.appendingPathComponent("store.json"))
        let s = makeStore()
        XCTAssertNotNil(s.loadError)
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("store.corrupt-") })
        s.record(MomentEvent(id: UUID(), date: clock, source: .voice, subject: nil, level: 1, category: nil, isJoke: false))
        XCTAssertEqual(makeStore().events.count, 1)
        s.wipeEverything()
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix("store.corrupt-") })
    }

    func testStoredSilentStyleDoesNotQuarantine() throws {
        let s = makeStore(); s.settings.userName = "A"; s.save()
        let url = base.appendingPathComponent("store.json")
        let raw = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"gentle\"", with: "\"silent\"")
        XCTAssertTrue(raw.contains("silent"))
        try raw.write(to: url, atomically: true, encoding: .utf8)
        let s2 = makeStore()
        XCTAssertNil(s2.loadError)
        XCTAssertEqual(s2.settings.userName, "A")
        XCTAssertEqual(s2.settings.notifyStyle, .gentle)
    }

    func testCloseIncomingStripsHits() {
        let s = makeStore()
        let r = ScanResult(level: 3, tier3: false, matched: true, categories: ["c"],
                           hits: [Hit(phrase: "rawsnippet", category: "c", tier: 3)], isJoke: false, realRiskSignal: true)
        let i = IncomingItem(id: UUID(), sender: "Sam", text: "t", result: r, level: 3, created: clock)
        s.pendingIncoming[i.id] = i
        s.closeIncoming(i.id)
        XCTAssertTrue(s.pendingIncoming[i.id]!.result.hits.isEmpty)
        let raw = try! String(contentsOf: base.appendingPathComponent("store.json"), encoding: .utf8)
        XCTAssertFalse(raw.contains("rawsnippet"))
    }

    func testOldIncomingWithoutDismissedDecodes() throws {
        let i = item("x", at: clock)
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(i)) as! [String: Any]
        obj.removeValue(forKey: "dismissed")
        let back = try JSONDecoder().decode(IncomingItem.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertFalse(back.dismissed)
    }

    func testWipeEverythingRemovesAllFiles() throws {
        let s = makeStore()
        s.record(MomentEvent(id: UUID(), date: clock, source: .friend, subject: "Sam", level: 3, category: "c", isJoke: false))
        let i = item("hi", at: clock); s.pendingIncoming[i.id] = i; s.save()
        s.senderHistory.append("Sam", text: "hello")
        s.jokeTrend.record(subject: "self")
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("store.json").path))
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("jokes.json").path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("senders").path).isEmpty)

        s.wipeEverything()

        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("store.json").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("jokes.json").path))
        XCTAssertTrue(((try? fm.contentsOfDirectory(atPath: base.appendingPathComponent("senders").path)) ?? []).isEmpty)
        XCTAssertTrue(s.events.isEmpty); XCTAssertTrue(s.pendingIncoming.isEmpty)
        XCTAssertNil(s.settings.userName)
    }
}
