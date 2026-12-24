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
