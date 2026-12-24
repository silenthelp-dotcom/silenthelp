import XCTest
@testable import SilentHelp

final class WeeklyPlanTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }()
    func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    // Wed 2026-12-23 -> week starts Mon 2026-12-21
    var wed: Date { date(2026, 12, 23) }

    func plan(_ goals: [String] = ["Sleep", "Walk"]) -> WeeklyPlan {
        var p = WeeklyPlan.empty(now: wed, calendar: cal)
        for g in goals { XCTAssertTrue(p.addGoal(g)) }
        return p
    }

    func testDefaultsUnknown() {
        let p = plan()
        XCTAssertEqual(p.weekStart, date(2026, 12, 21).addingTimeInterval(-12 * 3600))
        XCTAssertEqual(p.marks["Sleep"], Array(repeating: .unknown, count: 7))
        XCTAssertEqual(p.summary(), "Done 0 · Partial 0 · Missed 0 · Unknown 14")
    }

    func testCycleOrder() {
        XCTAssertEqual(DayMark.done.next, .partial)
        XCTAssertEqual(DayMark.partial.next, .missed)
        XCTAssertEqual(DayMark.missed.next, .unknown)
        XCTAssertEqual(DayMark.unknown.next, .done)
        var p = plan()
        p.cycle(goal: "Sleep", day: 2)
        XCTAssertEqual(p.marks["Sleep"]![2], .done)
    }

    func testSummaryCounts() {
        var p = plan()
        p.set(.done, goal: "Sleep", day: 0); p.set(.done, goal: "Sleep", day: 1)
        p.set(.done, goal: "Walk", day: 0); p.set(.done, goal: "Walk", day: 1)
        p.set(.partial, goal: "Walk", day: 2)
        XCTAssertEqual(p.summary(), "Done 4 · Partial 1 · Missed 0 · Unknown 9")
    }

    func testRatioIgnoresUnknown() {
        var p = plan()
        XCTAssertNil(p.completionRatio)
        XCTAssertNil(WeeklyPlan.empty(now: wed, calendar: cal).completionRatio)
        p.set(.done, goal: "Sleep", day: 0)
        p.set(.partial, goal: "Sleep", day: 1)
        p.set(.missed, goal: "Sleep", day: 2)
        p.set(.missed, goal: "Walk", day: 0)
        XCTAssertEqual(p.completionRatio!, 1.5 / 4, accuracy: 1e-9)
    }

    func testMaxThreeGoals() {
        var p = plan(["a", "b", "c"])
        XCTAssertFalse(p.canAddGoal)
        XCTAssertFalse(p.addGoal("d"))
        XCTAssertEqual(p.goals, ["a", "b", "c"])
        var q = plan(["a"]); XCTAssertFalse(q.addGoal("a"), "duplicates rejected"); XCTAssertFalse(q.addGoal("  "))
    }

    func testNewWeekResetsMarksKeepsGoals() {
        var p = plan()
        p.set(.done, goal: "Sleep", day: 0)
        p.note = "hard week"
        XCTAssertEqual(p.rolledOver(now: date(2026, 12, 27), calendar: cal).weekStart, p.weekStart, "Sunday: same week")
        let n = p.rolledOver(now: date(2026, 12, 28), calendar: cal)
        XCTAssertEqual(n.goals, ["Sleep", "Walk"])
        XCTAssertEqual(n.marks["Sleep"], Array(repeating: .unknown, count: 7))
        XCTAssertEqual(n.note, "")
        XCTAssertEqual(n.weekStart, cal.startOfDay(for: date(2026, 12, 28)))
    }

    func testRenameMovesMarksAndRemoveDrops() {
        var p = plan()
        p.set(.done, goal: "Sleep", day: 3)
        XCTAssertTrue(p.renameGoal("Sleep", to: "Sleep 8h"))
        XCTAssertNil(p.marks["Sleep"])
        XCTAssertEqual(p.marks["Sleep 8h"]![3], .done)
        XCTAssertEqual(p.goals, ["Sleep 8h", "Walk"])
        XCTAssertFalse(p.renameGoal("Sleep 8h", to: "Walk"))
        p.removeGoal("Walk")
        XCTAssertNil(p.marks["Walk"])
        XCTAssertEqual(p.goals, ["Sleep 8h"])
    }

    func testOldStoreDecodesAndMarksPadded() throws {
        let json = #"{"goals":["a"],"marks":{"a":["done"]},"note":"","weekStart":0}"#
        let p = try JSONDecoder().decode(WeeklyPlan.self, from: Data(json.utf8))
        XCTAssertEqual(p.marksFor("a").count, 7)
        XCTAssertEqual(p.marksFor("a")[0], .done)
        XCTAssertEqual(p.marksFor("a")[6], .unknown)
    }

    func testShareBodyFormat() {
        var p = plan()
        for (i, m) in [DayMark.done, .done, .partial, .missed, .unknown, .unknown, .done].enumerated() {
            p.set(m, goal: "Sleep", day: i)
        }
        p.note = "Proud of Monday."
        let b = p.shareBody(calendar: cal)
        XCTAssertEqual(b, """
        My week (Dec 21–Dec 27):
        Sleep: ✓✓½✕??✓
        Walk: ???????
        Done 3 · Partial 1 · Missed 1 · Unknown 9

        Proud of Monday.
        """)
    }

    func testDSTSpringForwardSundayToMonday() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        ny.firstWeekday = 2
        func d(_ m: Int, _ day: Int, _ h: Int) -> Date { ny.date(from: DateComponents(year: 2026, month: m, day: day, hour: h))! }
        // DST starts Sun 2026-03-08; week of Mon 03-02.
        let p = WeeklyPlan.empty(now: d(3, 4, 12), calendar: ny)
        XCTAssertEqual(p.weekStart, ny.startOfDay(for: d(3, 2, 12)))
        XCTAssertEqual(p.todayIndex(now: d(3, 8, 23), calendar: ny), 6)
        XCTAssertEqual(p.rolledOver(now: d(3, 8, 23), calendar: ny).weekStart, p.weekStart)
        let n = p.rolledOver(now: d(3, 9, 0), calendar: ny)
        XCTAssertEqual(n.weekStart, ny.startOfDay(for: d(3, 9, 12)))
        XCTAssertEqual(n.todayIndex(now: d(3, 9, 0), calendar: ny), 0)
    }

    func testNormalizeDedupesAndCaps() {
        var p = WeeklyPlan(goals: ["a", "a", "b", "c", "d"], marks: [:], note: "", weekStart: wed)
        p.normalize()
        XCTAssertEqual(p.goals, ["a", "b", "c"])
        XCTAssertEqual(p.marks.count, 3)
    }
}
