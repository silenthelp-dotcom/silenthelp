import XCTest
@testable import SilentHelp

@MainActor
final class WearablesTests: XCTestCase {
    func testCSVBlankIsNil() throws {
        let d = try CSVImport.parse("date,sleep_hours,steps,resting_hr\n2026-12-20,7.5,,58\n2026-12-21,,9000,\n")
        XCTAssertEqual(d.count, 2)
        XCTAssertEqual(d[0].sleepHours, 7.5); XCTAssertNil(d[0].steps); XCTAssertEqual(d[0].restingHR, 58)
        XCTAssertNil(d[1].sleepHours); XCTAssertEqual(d[1].steps, 9000); XCTAssertNil(d[1].restingHR)
        XCTAssertEqual(d[0].source, "CSV")
    }

    func testCSVBadHeaderThrows() {
        XCTAssertThrowsError(try CSVImport.parse("day,sleep,steps\n2026-12-20,7,1\n"))
        XCTAssertThrowsError(try CSVImport.parse(""))
    }

    func testCSVHeaderTolerance() throws {
        let d = try CSVImport.parse("\u{FEFF} Date, Sleep_Hours ,steps,RESTING_HR\r\n2026-12-20,6,100,60\r\n")
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].sleepHours, 6)
    }

    func testCSVKeepsLast7ByDate() throws {
        var csv = "date,sleep_hours,steps,resting_hr\n"
        for day in (1...10).reversed() { csv += String(format: "2026-12-%02d,%d,,\n", day, day) }
        let d = try CSVImport.parse(csv)
        XCTAssertEqual(d.count, 7)
        XCTAssertEqual(d.map { $0.sleepHours }, (4...10).map { Double($0) })
    }

    func testCSVBadDateThrows() {
        XCTAssertThrowsError(try CSVImport.parse("date,sleep_hours,steps,resting_hr\n12/20/2026,7,1,1\n"))
    }

    func day(_ s: Double?) -> DaySummary { DaySummary(date: Date(), sleepHours: s, steps: nil, restingHR: nil, source: "CSV") }

    func testAverageSleepIgnoresUnknown() {
        XCTAssertEqual(averageSleep([day(6), day(nil), day(8)]), 7)
    }

    func testAllUnknownAverageNil() {
        XCTAssertNil(averageSleep([day(nil), day(nil)]))
        XCTAssertNil(averageSleep([]))
    }

    func testStorePersistsWearablesAndOldStoreDecodes() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("w-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let s = AppStore(baseDirectory: base)
        s.wearables = [day(7)]
        s.save()
        XCTAssertEqual(AppStore(baseDirectory: base).wearables.count, 1)
        // Old store file without a wearables key still decodes (settings preserved).
        let url = base.appendingPathComponent("store.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        obj.removeValue(forKey: "wearables")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        let old = AppStore(baseDirectory: base)
        XCTAssertNil(old.loadError)
        XCTAssertEqual(old.wearables.count, 0)
    }

    func testWipeClearsWearables() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("w-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let s = AppStore(baseDirectory: base)
        s.wearables = [day(7)]; s.save()
        s.wipeEverything()
        XCTAssertTrue(s.wearables.isEmpty)
        XCTAssertTrue(AppStore(baseDirectory: base).wearables.isEmpty)
    }

    func testMergeKeepsCSVWhenHealthEmptyAndHealthWinsWhereItHasData() {
        let cal = Calendar.current
        let d1 = cal.startOfDay(for: Date()), d0 = cal.date(byAdding: .day, value: -1, to: d1)!
        let csv = [DaySummary(date: d0, sleepHours: 7, steps: 100, restingHR: 60, source: "CSV"),
                   DaySummary(date: d1, sleepHours: 6, steps: nil, restingHR: nil, source: "CSV")]
        let empty = [DaySummary(date: d0, sleepHours: nil, steps: nil, restingHR: nil, source: "Apple Health"),
                     DaySummary(date: d1, sleepHours: nil, steps: nil, restingHR: nil, source: "Apple Health")]
        XCTAssertEqual(mergeWearables(existing: csv, incoming: empty), csv)
        let partial = [DaySummary(date: d0, sleepHours: nil, steps: nil, restingHR: nil, source: "Apple Health"),
                       DaySummary(date: d1, sleepHours: 8, steps: 5, restingHR: nil, source: "Apple Health")]
        let m = mergeWearables(existing: csv, incoming: partial)
        XCTAssertEqual(m[0], csv[0]); XCTAssertEqual(m[1], partial[1])
    }
}
