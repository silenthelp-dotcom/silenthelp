import SwiftUI
import UniformTypeIdentifiers

/// Wearables: import a few numbers, keep where each came from visible, and treat gaps as unknown.
struct WearablesView: View {
    @State private var store = AppStore.shared
    @State private var importing = false
    @State private var busy = false
    @State private var message: String?
    @State private var messageIsError = false

    private var days: [DaySummary] { store.wearables }

    /// The 7 days ending at the newest stored day, with missing dates shown as unknown rows.
    private var rows: [(date: Date, day: DaySummary?)] {
        let cal = Calendar.current
        let end = days.map(\.date).max() ?? cal.startOfDay(for: Date())
        return (0..<7).reversed().map { back in
            let d = cal.date(byAdding: .day, value: -back, to: end)!
            return (d, days.first { cal.isDate($0.date, inSameDayAs: d) })
        }
    }

    var body: some View {
        let shown = rows.compactMap(\.day)
        let stale = (days.map(\.date).max()).map { $0 < Date().addingTimeInterval(-8 * 86400) } ?? false
        let known = shown.filter { $0.sleepHours != nil }.count
        ScreenScaffold(title: "Wearables") {
            Text("Wearables").kickerStyle().fadeUp(index: 0)
            Text("Import selected observations, keep their origin visible, and treat missing data as unknown.")
                .font(Theme.font(15)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .fadeUp(index: 1)

            GlassCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Average sleep").font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    if let avg = averageSleep(shown) {
                        Text(String(format: "%.1f h", avg)).font(Theme.font(30, weight: .bold))
                            .foregroundStyle(stale ? Theme.secondary : .white)
                    } else {
                        Text("unknown").font(Theme.font(24, weight: .bold)).foregroundStyle(Theme.secondary)
                    }
                    Text("based on \(known) of 7 nights").font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    if let newest = days.map(\.date).max() {
                        Text("Last data: \(newest.formatted(.dateTime.month(.abbreviated).day()))" + (stale ? " (older than 8 days, not used for your battery)" : ""))
                            .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .fadeUp(index: 2)

            VStack(spacing: 8) {
                ForEach(rows, id: \.date) { row in WearableRow(date: row.date, day: row.day) }
            }
            .fadeUp(index: 3)

            if let message {
                Text(message)
                    .font(Theme.font(13)).foregroundStyle(messageIsError ? Theme.urgent : Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(message)
            }

            VStack(spacing: 10) {
                if HealthKitSupport.isEnabled {
                    GlassButton(title: busy ? "Reading Apple Health…" : "Connect Apple Health", systemImage: "heart.fill") { connectHealth() }
                        .disabled(busy)
                }
                GlassButton(title: "Import CSV", systemImage: "doc.text") { importing = true }
                Text("CSV columns: date,sleep_hours,steps,resting_hr. Dates like 2026-12-20; leave a cell blank when unknown.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fadeUp(index: 4)

            GlassCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Worth knowing").font(Theme.font(14, weight: .medium)).foregroundStyle(.white)
                    Text("Gaps happen when a device isn't worn or access is denied. Those days show as unknown, not zero.")
                    Text("Sensor readings don't prove anything clinical.")
                    Text("Numbers stay on this phone.")
                }
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .fadeUp(index: 5)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            handleFile(result)
        }
    }

    private func show(_ text: String, error: Bool) { message = text; messageIsError = error }

    private func handleFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure: show("Couldn't open that file.", error: true)
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                let parsed = try CSVImport.parse(text)
                guard !parsed.isEmpty else { show("That file has no days in it.", error: true); return }
                store.wearables = parsed; store.save()
                show("Imported \(parsed.count) day\(parsed.count == 1 ? "" : "s") from CSV.", error: false)
            } catch {
                show((error as? LocalizedError)?.errorDescription ?? "Couldn't read that file.", error: true)
            }
        }
    }

    private func connectHealth() {
        #if HEALTHKIT_YES
        busy = true
        Task {
            defer { busy = false }
            do {
                let parsed = try await HealthSource().last7Days()
                let any = parsed.contains { $0.sleepHours != nil || $0.steps != nil || $0.restingHR != nil }
                guard any else {
                    show("Nothing came back from Apple Health. Access may be off, or the watch wasn't worn. Your saved days are unchanged.", error: false)
                    return
                }
                store.wearables = mergeWearables(existing: store.wearables, incoming: parsed); store.save()
                show("Imported from Apple Health. Days it had no data for keep what was saved.", error: false)
            } catch {
                show("Couldn't read Apple Health.", error: true)
            }
        }
        #endif
    }
}

private struct WearableRow: View {
    let date: Date
    let day: DaySummary?

    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE\nd MMM"; return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(Self.fmt.string(from: date))
                .font(Theme.font(13, weight: .medium)).foregroundStyle(.white)
                .frame(width: 64, alignment: .leading)
            cell("Sleep", day?.sleepHours.map { String(format: "%.1f h", $0) })
            cell("Steps", day?.steps.map { $0.formatted() })
            cell("Resting HR", day?.restingHR.map { "\($0) bpm" })
        }
        .padding(12)
        .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func cell(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Theme.font(10)).foregroundStyle(Theme.secondary)
            if let value {
                Text(value).font(Theme.font(14, weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                Text(day?.source ?? "")
                    .font(Theme.font(9)).foregroundStyle(Theme.secondary).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            } else {
                Text("unknown").font(Theme.font(14)).foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
extension WearablesView {
    /// Simulator check only (`-openRoute wearables -seedWearables YES`): 7 days ending yesterday, with gaps.
    static var debugCSV: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let cal = Calendar.current
        func d(_ back: Int) -> String { f.string(from: cal.date(byAdding: .day, value: -back, to: Date())!) }
        return """
        date,sleep_hours,steps,resting_hr
        \(d(7)),7.5,8200,58
        \(d(6)),6.2,,59
        \(d(5)),,10400,
        \(d(3)),5.4,3100,61
        \(d(2)),7.1,,60
        \(d(1)),,6500,58
        """
    }
}
#endif
