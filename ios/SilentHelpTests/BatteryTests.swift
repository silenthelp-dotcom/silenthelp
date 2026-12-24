import XCTest
@testable import SilentHelp

final class BatteryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func ev(_ src: MomentEvent.Source = .checkText, level: Int = 2, joke: Bool = false, daysAgo: Double = 1) -> MomentEvent {
        MomentEvent(id: UUID(), date: now.addingTimeInterval(-daysAgo * 86400), source: src, subject: nil,
                    level: level, category: nil, isJoke: joke)
    }

    func testBatteryStartsAt80() {
        let r = Battery.compute(events: [], weeklyRatio: nil, sleepAvgHours: nil, now: now)
        XCTAssertEqual(r.value, 80)
        XCTAssertTrue(r.sources.isEmpty)
    }

    func testSelfEventsAndFriendIgnored() {
        let r = Battery.compute(events: [ev(.voice), ev(.selfKeyboard, level: 3), ev(.friend, level: 4), ev(.checkText, level: 1)],
                                weeklyRatio: nil, sleepAvgHours: nil, now: now)
        XCTAssertEqual(r.value, 72)
        XCTAssertEqual(r.sources, ["2 check-ins"])
    }

    func testJokePenaltyAndWeekly() {
        let j = Battery.compute(events: [ev(level: 0, joke: true)], weeklyRatio: nil, sleepAvgHours: nil, now: now)
        XCTAssertEqual(j.value, 78)
        XCTAssertEqual(Battery.compute(events: [], weeklyRatio: 1.0, sleepAvgHours: nil, now: now).value, 90)
        XCTAssertEqual(Battery.compute(events: [], weeklyRatio: 0.0, sleepAvgHours: nil, now: now).value, 70)
        XCTAssertEqual(Battery.compute(events: [], weeklyRatio: 0.5, sleepAvgHours: nil, now: now).value, 80)
    }

    func testBatteryClamps() {
        let many = (0..<40).map { _ in ev(level: 4) }
        let low = Battery.compute(events: many, weeklyRatio: 0, sleepAvgHours: 4, now: now)
        XCTAssertEqual(low.value, 0)
        XCTAssertEqual(Battery.compute(events: [], weeklyRatio: 5, sleepAvgHours: nil, now: now).value, 90)
    }

    func testBatteryIgnoresOlderThan7Days() {
        let r = Battery.compute(events: [ev(daysAgo: 8), ev(level: 3, daysAgo: 30)], weeklyRatio: nil, sleepAvgHours: nil, now: now)
        XCTAssertEqual(r.value, 80)
    }

    func testBatterySleepPenalty() {
        let r = Battery.compute(events: [], weeklyRatio: nil, sleepAvgHours: 5.5, now: now)
        XCTAssertEqual(r.value, 70)
        XCTAssertTrue(r.sources.contains("Sleep"))
        XCTAssertEqual(Battery.compute(events: [], weeklyRatio: nil, sleepAvgHours: 6, now: now).value, 80)
    }

    func testBatteryNilSleepNoPenalty() {
        let r = Battery.compute(events: [], weeklyRatio: nil, sleepAvgHours: nil, now: now)
        XCTAssertEqual(r.value, 80)
        XCTAssertFalse(r.sources.contains("Sleep"))
    }

    func testExactlySevenDaysBoundaryIncluded() {
        XCTAssertEqual(Battery.compute(events: [ev(daysAgo: 7)], weeklyRatio: nil, sleepAvgHours: nil, now: now).value, 76)
        XCTAssertEqual(Battery.compute(events: [ev(daysAgo: 7.001)], weeklyRatio: nil, sleepAvgHours: nil, now: now).value, 80)
    }

    func testJokeAtModerateLevelPenalisedTwice() {
        // Pins current behaviour: -4 for level>=2 and -2 for the joke hit.
        XCTAssertEqual(Battery.compute(events: [ev(level: 2, joke: true)], weeklyRatio: nil, sleepAvgHours: nil, now: now).value, 74)
    }
}
