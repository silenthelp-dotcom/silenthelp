import XCTest
@testable import SilentHelpCore

final class PolicyTests: XCTestCase {
    var dir: URL!
    var clock = Clock()

    final class Clock: @unchecked Sendable {
        var t = Date(timeIntervalSince1970: 1_800_000_000)
    }

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("policy-\(UUID().uuidString)")
        clock = Clock()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func scan(level: Int, tier3: Bool = false, real: Bool = false) -> ScanResult {
        ScanResult(level: level, tier3: tier3, matched: level > 0, categories: [], hits: [],
                   isJoke: false, realRiskSignal: real)
    }

    func testModelCannotLowerRealRisk() {
        XCTAssertEqual(Decision.combine(rules: scan(level: 3, real: true), model: 0), 3)
        XCTAssertEqual(Decision.combine(rules: scan(level: 4, tier3: true), model: 1), 4)
        XCTAssertEqual(Decision.combine(rules: scan(level: 3), model: 1), 1)
    }
    func testModelRefusalUsesRules() {
        XCTAssertEqual(Decision.combine(rules: scan(level: 2), model: nil), 2)
    }
    func testModelCanRaise() {
        XCTAssertEqual(Decision.combine(rules: scan(level: 1), model: 3), 3)
        XCTAssertEqual(Decision.combine(rules: scan(level: 1), model: 9), 4)
    }
    func testMatchedStressNeverErasedByModel() {
        let r = Detector.scan("im stressed")
        XCTAssertTrue(r.matched); XCTAssertFalse(r.isJoke)
        let lvl = Decision.combine(rules: r, model: 0)
        XCTAssertGreaterThanOrEqual(lvl, 1)
        XCTAssertEqual(Decision.alert(level: lvl, tier3: r.tier3, isJoke: r.isJoke), .gentle)
        let joke = Detector.scan("kms this test 💀")
        XCTAssertEqual(Decision.alert(level: Decision.combine(rules: joke, model: 0), tier3: joke.tier3, isJoke: joke.isJoke), .none)
    }

    func testAlertMapping() {
        XCTAssertEqual(Decision.alert(level: 0, tier3: false, isJoke: false), .none)
        XCTAssertEqual(Decision.alert(level: 1, tier3: false, isJoke: false), .gentle)
        XCTAssertEqual(Decision.alert(level: 1, tier3: false, isJoke: true), .none)
        XCTAssertEqual(Decision.alert(level: 2, tier3: false, isJoke: false), .gentle)
        XCTAssertEqual(Decision.alert(level: 3, tier3: false, isJoke: false), .gentle)
        XCTAssertEqual(Decision.alert(level: 4, tier3: false, isJoke: false), .urgent)
        XCTAssertEqual(Decision.alert(level: 2, tier3: true, isJoke: false), .urgent)
    }
    func testHistoryExpiresAfter24h() {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        h.append("amy", text: "one")
        clock.t += 23 * 3600
        h.append("amy", text: "two")
        XCTAssertEqual(h.recent("amy"), ["one", "two"])
        clock.t += 2 * 3600
        XCTAssertEqual(h.recent("amy"), ["two"])
        XCTAssertEqual(h.recent("bob"), [])
    }
    func testHistoryCapsAndTruncates() {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        for i in 0..<25 { h.append("amy", text: "m\(i)") }
        let r = h.recent("amy")
        XCTAssertEqual(r.count, 8)
        XCTAssertEqual(r.last, "m24")
        h.append("amy", text: String(repeating: "x", count: 900))
        XCTAssertEqual(h.recent("amy").last?.count, 500)
    }
    func testCooldown90s() {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        XCTAssertTrue(h.claimNotification("amy", level: 2))
        clock.t += 30
        XCTAssertFalse(h.claimNotification("amy", level: 2))
        XCTAssertTrue(h.claimNotification("amy", level: 4))
        clock.t += 100
        XCTAssertTrue(h.claimNotification("amy", level: 2))
    }
    func testJokeTrendFiveOfSeven() {
        let store = dir.appendingPathComponent("jt.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let j = JokeTrend(store: store, now: { self.clock.t })
        for _ in 0..<4 { j.record(subject: "self"); clock.t += 86400 }
        XCTAssertFalse(j.shouldCheckIn(subject: "self"))
        j.record(subject: "self")
        XCTAssertTrue(j.shouldCheckIn(subject: "self"))
        j.markCheckedIn(subject: "self")
        XCTAssertFalse(j.shouldCheckIn(subject: "self"))
        for _ in 0..<6 {
            clock.t += 86400
            j.record(subject: "self")
            XCTAssertFalse(j.shouldCheckIn(subject: "self"))
        }
        clock.t += 86400
        j.record(subject: "self")
        XCTAssertTrue(j.shouldCheckIn(subject: "self"))
    }
    func testSweepDeletesExpiredFiles() {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        h.append("amy", text: "x")
        clock.t += 25 * 3600
        h.sweep()
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.count ?? 0, 0)
    }
    func testClaimFailsOpenOnReadFailure() throws {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        h.append("amy", text: "x")
        let f = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)[0]
        try FileManager.default.removeItem(at: f)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        XCTAssertTrue(h.claimNotification("amy", level: 2))
        XCTAssertTrue(h.lastReadFailed)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        XCTAssertEqual((try FileManager.default.contentsOfDirectory(atPath: f.path)).count, 0)
        h.resetReadFailure()
        XCTAssertFalse(h.lastReadFailed)
    }
    func testPurgeAllRemovesFiles() {
        let h = SenderHistory(directory: dir, now: { self.clock.t })
        h.append("amy", text: "x"); h.append("bob", text: "y")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.count, 2)
        h.purgeAll()
        XCTAssertEqual(h.recent("amy"), [])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.count ?? 0, 0)
        let store = dir.appendingPathComponent("jt.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let j = JokeTrend(store: store, now: { self.clock.t })
        j.record(subject: "self")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
        j.purgeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
    }
}
