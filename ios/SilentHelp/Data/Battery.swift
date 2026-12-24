import Foundation

/// Mental Battery: a gentle 0-100 estimate from the last 7 days. Never a diagnosis.
enum Battery {
    static func compute(events: [MomentEvent], weeklyRatio: Double?, sleepAvgHours: Double?,
                        now: Date) -> (value: Int, sources: [String]) {
        var v = 80
        var sources: [String] = []
        let cutoff = now.addingTimeInterval(-7 * 86400)
        let selfEvents = events.filter { $0.source != .friend && $0.date >= cutoff && $0.date <= now }

        let checkIns = selfEvents.filter { $0.level >= 2 }.count
        if checkIns > 0 { v -= 4 * checkIns; sources.append("\(checkIns) check-in\(checkIns == 1 ? "" : "s")") }

        let jokes = selfEvents.filter { $0.isJoke }.count
        if jokes > 0 { v -= 2 * jokes; sources.append("\(jokes) joke\(jokes == 1 ? "" : "s")") }

        if let r = weeklyRatio {
            v += max(-10, min(10, Int((r - 0.5) * 20)))
            sources.append("Weekly care")
        }
        if let s = sleepAvgHours, s < 6 { v -= 10; sources.append("Sleep") }
        return (max(0, min(100, v)), sources)
    }
}
