import Foundation

enum DayMark: String, Codable { case done, partial, missed, unknown }

/// Fields only; Task 16 adds logic.
struct WeeklyPlan: Codable {
    var goals: [String]
    var marks: [String: [DayMark]]
    var note: String
    var weekStart: Date

    static func empty(now: Date = Date()) -> WeeklyPlan {
        let cal = Calendar.current
        let start = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
        return WeeklyPlan(goals: [], marks: [:], note: "", weekStart: start)
    }
}
