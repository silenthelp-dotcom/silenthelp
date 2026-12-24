import Foundation

/// One day of imported wearable numbers. Values only: no raw samples are ever stored.
/// nil means unknown (not worn, no access, blank cell), never zero.
struct DaySummary: Codable, Equatable {
    let date: Date          // start of the local day (sleep: the morning the night ended)
    let sleepHours: Double?
    let steps: Int?
    let restingHR: Int?
    let source: String      // "Apple Health" | "CSV"
}

protocol WearableSource {
    func last7Days() async throws -> [DaySummary]
}

/// Mean of the known sleep values; nil when none are known.
func averageSleep(_ days: [DaySummary]) -> Double? {
    let known = days.compactMap(\.sleepHours)
    guard !known.isEmpty else { return nil }
    return known.reduce(0, +) / Double(known.count)
}

/// Whether the Connect Apple Health button should exist in this build and on this device.
enum HealthKitSupport {
    static var isEnabled: Bool {
        #if HEALTHKIT_YES
        return HealthSource.isAvailable
        #else
        return false
        #endif
    }
}

/// Apple Health wins for days where it returned any value; other days keep what was already stored.
/// Days Health returned empty never overwrite existing data. Result: newest 7 days, oldest first.
func mergeWearables(existing: [DaySummary], incoming: [DaySummary]) -> [DaySummary] {
    let cal = Calendar.current
    var byDay = Dictionary(existing.map { (cal.startOfDay(for: $0.date), $0) }, uniquingKeysWith: { _, b in b })
    for d in incoming where d.sleepHours != nil || d.steps != nil || d.restingHR != nil {
        byDay[cal.startOfDay(for: d.date)] = d
    }
    return Array(byDay.values.sorted { $0.date < $1.date }.suffix(7))
}
