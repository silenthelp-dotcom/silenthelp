import Foundation

enum CSVImportError: LocalizedError {
    case badHeader
    case badRow(line: Int)

    var errorDescription: String? {
        switch self {
        case .badHeader: return "That file doesn't look right. The first line should be: date,sleep_hours,steps,resting_hr"
        case .badRow(let n): return "Line \(n) couldn't be read. Use dates like 2026-12-20 and plain numbers, or leave a cell blank."
        }
    }
}

enum CSVImport {
    static let header = ["date", "sleep_hours", "steps", "resting_hr"]

    /// Plain comma-separated values, no quoting. Blank cell -> nil. Keeps the 7 most recent dates, oldest first.
    static func parse(_ csv: String) throws -> [DaySummary] {
        let text = csv.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              first.split(separator: ",", omittingEmptySubsequences: false)
                .map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) == header
        else { throw CSVImportError.badHeader }

        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = cal; f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"; f.isLenient = false

        var byDay: [Date: DaySummary] = [:]
        var seenHeader = false
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if !seenHeader { seenHeader = true; continue }
            let cells = raw.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 4, let date = f.date(from: cells[0]) else { throw CSVImportError.badRow(line: i + 1) }
            func num(_ s: String, max: Double) throws -> Double? {
                if s.isEmpty { return nil }
                guard let v = Double(s), v.isFinite, v >= 0, v <= max else { throw CSVImportError.badRow(line: i + 1) }
                return v
            }
            let day = cal.startOfDay(for: date)
            byDay[day] = DaySummary(date: day,
                                    sleepHours: try num(cells[1], max: 24),
                                    steps: try num(cells[2], max: 1_000_000).map { Int($0) },
                                    restingHR: try num(cells[3], max: 300).map { Int($0) },
                                    source: "CSV")
        }
        return Array(byDay.values.sorted { $0.date < $1.date }.suffix(7))
    }
}
