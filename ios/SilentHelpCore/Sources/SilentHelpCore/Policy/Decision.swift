import Foundation

public enum Alert: Equatable, Sendable { case none, gentle, urgent, checkIn }

public enum Decision {
    /// The model may raise any level; it may lower only when the rules found no
    /// real risk signal and no tier-3 crisis. `nil` (refusal/failure) uses rules.
    public static func combine(rules: ScanResult, model: Int?) -> Int {
        guard let model else { return min(max(rules.level, 0), 4) }
        let level: Int
        if model >= rules.level {
            level = model
        } else {
            level = (!rules.realRiskSignal && !rules.tier3) ? model : rules.level
        }
        return min(max(level, 0), 4)
    }

    public static func alert(level: Int, tier3: Bool) -> Alert {
        if tier3 || level >= 4 { return .urgent }
        if level >= 2 { return .gentle }
        return .none
    }
}
