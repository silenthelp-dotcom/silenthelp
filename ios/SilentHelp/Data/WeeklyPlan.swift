import Foundation

enum DayMark: String, Codable {
    case done, partial, missed, unknown

    /// Tap order: done → partial → missed → unknown → done.
    var next: DayMark {
        switch self {
        case .done: .partial
        case .partial: .missed
        case .missed: .unknown
        case .unknown: .done
        }
    }

    var glyph: String {
        switch self {
        case .done: "✓"
        case .partial: "½"
        case .missed: "✕"
        case .unknown: "?"
        }
    }

    var spoken: String { rawValue }
}

/// The agreed care plan for one week (Monday–Sunday). Stored shape is unchanged
/// (goals, marks, note, weekStart); everything below is computed or mutating logic.
struct WeeklyPlan: Codable {
    static let maxGoals = 3
    static let days = 7

    var goals: [String]
    var marks: [String: [DayMark]]
    var note: String
    var weekStart: Date

    // MARK: Calendar

    /// Weeks start on Monday in the user's current calendar.
    static func mondayCalendar(_ base: Calendar = .current) -> Calendar {
        var c = base
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    static func weekStart(containing now: Date, calendar: Calendar = .current) -> Date {
        let cal = mondayCalendar(calendar)
        return cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
    }

    static func empty(now: Date = Date(), calendar: Calendar = .current) -> WeeklyPlan {
        WeeklyPlan(goals: [], marks: [:], note: "", weekStart: weekStart(containing: now, calendar: calendar))
    }

    /// Column (0 = Monday … 6 = Sunday) for `now` if it falls in this plan's week.
    func todayIndex(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let cal = Self.mondayCalendar(calendar)
        let d = cal.dateComponents([.day], from: cal.startOfDay(for: weekStart), to: cal.startOfDay(for: now)).day ?? -1
        return (0..<Self.days).contains(d) ? d : nil
    }

    /// Note: a legacy store whose weekStart was a Sunday (older locale-based `empty`) is simply treated
    /// as the week it falls in; no migration (no real data yet).
    /// A fresh week when `now` is in a later week than `weekStart`; otherwise self.
    /// The old week's marks and note are discarded; the goals are carried over because
    /// they are the standing care plan, not that week's results.
    func rolledOver(now: Date = Date(), calendar: Calendar = .current) -> WeeklyPlan {
        let start = Self.weekStart(containing: now, calendar: calendar)
        guard start > weekStart else { return self }
        var p = WeeklyPlan(goals: goals, marks: [:], note: "", weekStart: start)
        p.normalize()
        return p
    }

    // MARK: Marks

    /// Always 7 entries, padding or trimming whatever is stored.
    func marksFor(_ goal: String) -> [DayMark] {
        var m = Array((marks[goal] ?? []).prefix(Self.days))
        while m.count < Self.days { m.append(.unknown) }
        return m
    }

    /// Drops duplicate/blank goals and any beyond the cap, and rebuilds marks (7 per goal).
    mutating func normalize() {
        var seen = Set<String>()
        goals = goals.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0).inserted }
        goals = Array(goals.prefix(Self.maxGoals))
        var out: [String: [DayMark]] = [:]
        for g in goals { out[g] = marksFor(g) }
        marks = out
    }

    mutating func set(_ mark: DayMark, goal: String, day: Int) {
        guard goals.contains(goal), (0..<Self.days).contains(day) else { return }
        var m = marksFor(goal)
        m[day] = mark
        marks[goal] = m
    }

    mutating func cycle(goal: String, day: Int) {
        guard (0..<Self.days).contains(day) else { return }
        set(marksFor(goal)[day].next, goal: goal, day: day)
    }

    // MARK: Goals

    var canAddGoal: Bool { goals.count < Self.maxGoals }

    @discardableResult
    mutating func addGoal(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, canAddGoal, !goals.contains(t) else { return false }
        goals.append(t)
        marks[t] = Array(repeating: .unknown, count: Self.days)
        return true
    }

    /// Renaming moves the goal's marks with it.
    @discardableResult
    mutating func renameGoal(_ old: String, to text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = goals.firstIndex(of: old), !t.isEmpty else { return false }
        if t == old { return true }
        guard !goals.contains(t) else { return false }
        goals[i] = t
        marks[t] = marksFor(old)
        marks[old] = nil
        return true
    }

    mutating func removeGoal(_ goal: String) {
        goals.removeAll { $0 == goal }
        marks[goal] = nil
    }

    // MARK: Summary

    func counts() -> (done: Int, partial: Int, missed: Int, unknown: Int) {
        var c = (done: 0, partial: 0, missed: 0, unknown: 0)
        for g in goals {
            for m in marksFor(g) {
                switch m {
                case .done: c.done += 1
                case .partial: c.partial += 1
                case .missed: c.missed += 1
                case .unknown: c.unknown += 1
                }
            }
        }
        return c
    }

    func summary() -> String {
        let c = counts()
        return "Done \(c.done) · Partial \(c.partial) · Missed \(c.missed) · Unknown \(c.unknown)"
    }

    /// (done + 0.5 × partial) / known; nil when there are no goals or nothing is marked.
    var completionRatio: Double? {
        let c = counts()
        let known = c.done + c.partial + c.missed
        guard known > 0 else { return nil }
        return (Double(c.done) + 0.5 * Double(c.partial)) / Double(known)
    }

    // MARK: Share

    /// Text for the user to review before sharing; never sent automatically.
    func shareBody(calendar: Calendar = .current) -> String {
        let cal = Self.mondayCalendar(calendar)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateFormat = "MMM d"
        let end = cal.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        var lines = ["My week (\(f.string(from: weekStart))–\(f.string(from: end))):"]
        for g in goals { lines.append("\(g): " + marksFor(g).map(\.glyph).joined()) }
        lines.append(summary())
        var out = lines.joined(separator: "\n")
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { out += "\n\n" + n }
        return out
    }
}
