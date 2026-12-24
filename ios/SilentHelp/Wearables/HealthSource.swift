#if HEALTHKIT_YES
import Foundation
import HealthKit

/// Read-only Apple Health import. Pulls numbers for the last 7 days and returns values only.
/// Missing data stays nil: denied access and non-wear look the same to HealthKit, and both are "unknown".
final class HealthSource: WearableSource, @unchecked Sendable {
    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private let store = HKHealthStore()
    private let cal = Calendar.current

    private var sleepType: HKCategoryType { HKCategoryType(.sleepAnalysis) }
    private var stepType: HKQuantityType { HKQuantityType(.stepCount) }
    private var hrType: HKQuantityType { HKQuantityType(.restingHeartRate) }

    func last7Days() async throws -> [DaySummary] {
        guard Self.isAvailable else { return [] }
        try await store.requestAuthorization(toShare: [], read: [sleepType, stepType, hrType])
        let today = cal.startOfDay(for: Date())
        let first = cal.date(byAdding: .day, value: -6, to: today)!
        async let sleep = sleepByNight(from: first)
        async let steps = dailyStat(stepType, option: .cumulativeSum, unit: .count(), from: first)
        async let hr = dailyStat(hrType, option: .discreteAverage, unit: HKUnit.count().unitDivided(by: .minute()), from: first)
        let (s, st, h) = try await (sleep, steps, hr)
        return (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: i, to: first)!
            return DaySummary(date: d, sleepHours: s[d], steps: st[d].map { Int($0.rounded()) },
                              restingHR: h[d].map { Int($0.rounded()) }, source: "Apple Health")
        }
    }

    /// Sum of asleep stages per night, attributed to the day the sleep ends. Overlapping samples
    /// from several sources are merged so time is not counted twice.
    private func sleepByNight(from first: Date) async throws -> [Date: Double] {
        let start = first.addingTimeInterval(-12 * 3600)
        let pred = HKQuery.predicateForSamples(withStart: start, end: Date())
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                                HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                HKCategoryValueSleepAnalysis.asleepREM.rawValue]
        let cal = self.cal
        let type = sleepType
        return try await withCheckedThrowingContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                var nights: [Date: [(Date, Date)]] = [:]
                for s in (samples as? [HKCategorySample]) ?? [] where asleep.contains(s.value) {
                    nights[cal.startOfDay(for: s.endDate), default: []].append((s.startDate, s.endDate))
                }
                var out: [Date: Double] = [:]
                for (day, iv) in nights where day >= first {
                    var total = 0.0, curEnd = Date.distantPast
                    for (a, b) in iv.sorted(by: { $0.0 < $1.0 }) {
                        let s = max(a, curEnd)
                        if b > s { total += b.timeIntervalSince(s) }
                        curEnd = max(curEnd, b)
                    }
                    out[day] = total / 3600
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }

    private func dailyStat(_ type: HKQuantityType, option: HKStatisticsOptions, unit: HKUnit, from first: Date) async throws -> [Date: Double] {
        let pred = HKQuery.predicateForSamples(withStart: first, end: Date())
        let cal = self.cal
        return try await withCheckedThrowingContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: pred, options: option,
                                                anchorDate: first, intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, error in
                if let error { cont.resume(throwing: error); return }
                var out: [Date: Double] = [:]
                results?.enumerateStatistics(from: first, to: Date()) { stat, _ in
                    let q = option == .cumulativeSum ? stat.sumQuantity() : stat.averageQuantity()
                    if let v = q?.doubleValue(for: unit) { out[cal.startOfDay(for: stat.startDate)] = v }
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }
}
#endif
