// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import Foundation
import SwiftUI
import os
import SilentHelpCore

/// Where keys type into: the extension's `textDocumentProxy`, or a buffer in
/// the app's DEBUG preview.
@MainActor
protocol KeyboardTextTarget: AnyObject {
    var contextBefore: String? { get }
    var autocapitalizes: Bool { get }
    var autocapMode: AutocapMode { get }
    func insert(_ text: String)
    func deleteBackward()
    func advanceInputMode()
    func moveCursor(by offset: Int)
}

extension KeyboardTextTarget {
    var autocapMode: AutocapMode { autocapitalizes ? .sentences : .none }
    func moveCursor(by offset: Int) {}
}

/// Runs the detector off the main thread. One serial queue: the warm-up is
/// enqueued first, so no scan can finish (and no strip can show) before the
/// detector is built. Text is never logged or stored.
final class StripScanner: @unchecked Sendable {
    struct Outcome: Sendable {
        let state: StripState
        let phrases: [String]
        let jokeable: Bool
        let jokeTap: KeyboardPolicy.JokeTap
        /// The text that was scanned (memory only; never logged or stored).
        let text: String
    }

    static let debounce: DispatchTimeInterval = .milliseconds(400)

    private let queue = DispatchQueue(label: "com.silenthelp.keyboard.scan", qos: .userInitiated)
    private let prefs: JokePrefs
    private let trend: JokeTrend
    private let lock = NSLock()
    private var latest = 0       // newest request generation (guarded by lock)
    private var recordedDay = "" // queue-confined: JokeTrend.record once per day per process

    init(prefs: JokePrefs, trend: JokeTrend) {
        self.prefs = prefs
        self.trend = trend
    }

    deinit { KeyboardMemory.log("scanner deinit") }

    /// Builds the bundle, regexes and indexes (~0.4 s) off the main thread.
    func warm(then done: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            _ = Detector.scan("warm up")
            KeyboardMemory.relieve()  // hand the build's transient pages back
            Task { @MainActor in done() }
        }
    }

    /// Newest request wins; older ones are skipped or dropped on delivery.
    func scan(_ text: String, generation: Int, deliver: @escaping @MainActor @Sendable (Outcome) -> Void) {
        lock.withLock { latest = max(latest, generation) }
        queue.async { [self] in
            guard lock.withLock({ latest == generation }) else { return }
            let r = Detector.scan(KeyboardPolicy.scanWindow(text))
            if r.isJoke { recordJokeDay() }
            let due = trend.shouldCheckIn(subject: "self")
            let state = KeyboardPolicy.strip(for: r, jokedPatterns: prefs.patterns, checkInDue: due)
            let out = Outcome(state: state, phrases: r.hits.map(\.phrase),
                              jokeable: KeyboardPolicy.acceptsJoke(r),
                              jokeTap: KeyboardPolicy.jokeTap(strip: state, result: r), text: text)
            Task { @MainActor [self] in
                if lock.withLock({ latest == generation }) { deliver(out) }
            }
        }
    }

    func markJoking(_ phrases: [String]) {
        queue.async { [self] in
            prefs.add(phrases)
            recordJokeDay()
        }
    }

    func markCheckedIn() {
        queue.async { [self] in trend.markCheckedIn(subject: "self") }
    }

    private func recordJokeDay() {
        let day = Date().formatted(.iso8601.year().month().day())
        if day == recordedDay { return }
        recordedDay = day
        trend.record(subject: "self")
    }
}

@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var strip: StripState = .hidden { didSet { if strip != oldValue { onStrip?() } } }
    @Published var expanded = false { didSet { if expanded != oldValue { onStrip?() } } }
    @Published private(set) var isWarm = false

    // Per-keystroke state is not @Published: the UIKit keys view is told
    // directly (onKeys), so no SwiftUI view re-renders per key.
    var shift: ShiftState = .off { didSet { if shift != oldValue { onKeys?() } } }
    var page: KeyPage = .letters { didSet { if page != oldValue { onKeys?() } } }
    var returnKey: ReturnKey = .return { didSet { if returnKey != oldValue { onKeys?() } } }
    var showsGlobe = false { didSet { if showsGlobe != oldValue { onKeys?() } } }
    var kind: KeyboardKind = .text { didSet { if kind != oldValue { onKeys?() } } }
    /// Suggestions off (autocorrectionType .no, email / URL / number fields).
    var suggestionsEnabled = true
    var language = "en_US"
    var metrics = KeyboardMetrics(width: 430)
    private(set) var suggestions: [Suggestion] = []

    var onKeys: (() -> Void)?
    var onStrip: (() -> Void)?
    var onSuggestions: (() -> Void)?

    weak var target: KeyboardTextTarget?
    private let scanner: StripScanner
    private var generation = 0
    private var pending: DispatchWorkItem?
    private var phrases: [String] = []
    private var lastShiftTap = Date.distantPast
    private let deleteRepeater = Repeater()
    private var engine = KeyboardTextEngine()
    private var speller: Speller?
    private var suggestionsQueued = false
    /// Whether the last scan may be marked "I'm joking" (no strong signal).
    private var jokeable = false
    private var jokeTap: KeyboardPolicy.JokeTap = .keepShowing
    /// Text the user hid a soft strip for with "I'm joking". The soft strip stays hidden while
    /// they keep typing the same message (text still starts with this); memory only.
    private var softHiddenFor: String?
    private var lastScannedText = ""

    /// Holding delete removes characters, then whole words after this many repeats.
    static let wordDeleteAfter = 12

    /// Compat for the DEBUG preview ("send", "return", or a word).
    var returnLabel: String {
        get {
            switch returnKey {
            case .return: return "return"
            case .send: return "send"
            case .word(let w, _): return w
            }
        }
        set {
            switch newValue {
            case "return": returnKey = .return
            case "send": returnKey = .send
            default: returnKey = .word(newValue, action: ["go", "search", "join", "route", "continue"].contains(newValue))
            }
        }
    }

    /// The bar row (or the expanded help) plus the keys.
    var totalHeight: CGFloat {
        (strip != .hidden && expanded ? metrics.expandedHeight : metrics.barHeight) + metrics.keysHeight
    }

    init(scanner: StripScanner) {
        self.scanner = scanner
    }

    deinit { KeyboardMemory.log("model deinit") }

    /// Keyboard's own sandbox: JokeTrend file + JokePrefs defaults.
    static func live() -> KeyboardModel {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let trend = JokeTrend(store: dir.appendingPathComponent("keyboard-joke-trend.json"))
        return KeyboardModel(scanner: StripScanner(prefs: JokePrefs(), trend: trend))
    }

    func start() {
        scanner.warm { [weak self] in
            guard let self else { return }
            self.isWarm = true
            KeyboardMemory.log("warm")
            self.scanNow()
            self.warmSpeller()
        }
    }

    // MARK: text changes

    /// Debounced 400 ms; the scan itself runs on the scanner's queue.
    func contextChanged() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.scanNow() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + StripScanner.debounce, execute: work)
    }

    func scanNow() {
        pending?.cancel()
        guard isWarm else { return }  // warm-up delivers a scan when done
        generation += 1
        scanner.scan(target?.contextBefore ?? "", generation: generation) { [weak self] out in
            self?.apply(out)
        }
    }

    private func apply(_ out: StripScanner.Outcome) {
        phrases = out.phrases
        jokeable = out.jokeable
        jokeTap = out.jokeTap
        lastScannedText = out.text
        var state = out.state
        if let hidden = softHiddenFor {
            if !out.text.hasPrefix(hidden) { softHiddenFor = nil }      // a different message
            else if state == .softCheck { state = .hidden }             // stronger strips still show
        }
        if state != strip {
            strip = state
            if strip == .hidden { expanded = false }
        }
        KeyboardMemory.log("scan")
    }

    // MARK: strip buttons

    func joking() {
        switch jokeTap {
        case .record:
            if strip == .checkIn { scanner.markCheckedIn() }
            // Phrases are recorded only for results without a strong signal.
            scanner.markJoking(jokeable ? phrases : [])
            expanded = false
            scanNow()  // the policy decides whether it may hide
        case .hideForCurrentText:
            // No phrase is recorded; the joke day still counts toward the check-in trend.
            scanner.markJoking([])
            softHiddenFor = lastScannedText
            expanded = false
            strip = .hidden
        case .keepShowing:
            scanner.markJoking([])  // joke day only, as before
            expanded = false
        }
    }

    func talk() {
        if strip == .checkIn { scanner.markCheckedIn() }
        expanded = true
    }

    func collapse() { expanded = false }

    // MARK: keys

    /// A character, space or return key.
    func typeKey(_ key: KeyKind) {
        switch key {
        case .char(let s): typeText(s)
        case .space: typeText(" ")
        case .ret: typeText("\n")
        default: break
        }
    }

    private func typeText(_ s: String) {
        let before = target?.contextBefore ?? ""
        let cased = page == .letters && shift != .off && kind != .url ? s.uppercased() : s
        apply(engine.type(cased, before: before))
        if page != .letters, KeyboardTextEngine.returnsToLetters(typed: s, previous: before.last) {
            page = .letters
        }
        if shift == .on { shift = .off }
        afterEdit()
    }

    /// A suggestion bar cell: replaces the word being typed, adds a space.
    func pick(_ s: Suggestion) {
        let before = target?.contextBefore ?? ""
        apply(KeyboardTextEngine.replaceWord(before: before, with: s.word))
        engine.reset()
        afterEdit()
    }

    func delete() {
        target?.deleteBackward()
        engine.reset()
        afterEdit()
    }

    /// Long-press delete after `wordDeleteAfter` repeats: the previous word.
    func deleteWord() {
        let n = KeyboardTextEngine.wordDeleteLength(before: target?.contextBefore ?? "")
        for _ in 0..<max(1, n) { target?.deleteBackward() }
        engine.reset()
        afterEdit()
    }

    func beginDelete() {
        deleteRepeater.start { [weak self] n in
            if n > Self.wordDeleteAfter { self?.deleteWord() } else { self?.delete() }
        }
    }
    func endDelete() { deleteRepeater.stop() }

    func moveCursor(by n: Int) {
        target?.moveCursor(by: n)
        engine.reset()
        afterEdit()
    }

    private func apply(_ edits: [KeyboardTextEngine.Edit]) {
        for e in edits {
            switch e {
            case .delete(let n): for _ in 0..<n { target?.deleteBackward() }
            case .insert(let s): target?.insert(s)
            }
        }
    }

    private func afterEdit() {
        autoShift()
        scheduleSuggestions()
        contextChanged()
    }

    /// Session over (keyboard dismissed / host gone): no key may keep acting.
    func endSession() {
        deleteRepeater.stop()
        pending?.cancel()
    }

    /// Single tap: one capital. Double tap (also from auto-shift): caps lock.
    func tapShift() {
        let now = Date()
        if shift == .locked {
            shift = .off
        } else if now.timeIntervalSince(lastShiftTap) < 0.35 {
            shift = .locked
        } else {
            shift = shift == .off ? .on : .off
        }
        lastShiftTap = shift == .locked ? .distantPast : now
    }

    func autoShift() {
        guard shift != .locked, let target else { return }
        let on = KeyboardTextEngine.shouldCapitalize(before: target.contextBefore ?? "", mode: target.autocapMode)
        shift = on ? .on : .off
    }

    func nextPage() { page = page == .letters ? .numbers : .letters }
    func symbolsToggle() { page = page == .symbols ? .numbers : .symbols }
    func globe() { target?.advanceInputMode() }

    // MARK: suggestions

    /// Coalesced: fast typing computes once per run-loop turn, after the keys.
    func scheduleSuggestions() {
        guard !suggestionsQueued else { return }
        suggestionsQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.suggestionsQueued = false
                self.updateSuggestions()
            }
        }
    }

    /// UITextChecker loads its dictionary on first use (~0.25 s); do that
    /// right after the detector warm-up instead of on the first keystroke.
    private func warmSpeller() {
        guard speller == nil else { return }
        speller = Speller()
        _ = speller?.suggestions(word: "warm", sentenceStart: false, language: language)
        KeyboardMemory.log("speller warm")
    }

    private func updateSuggestions() {
        var new: [Suggestion] = []
        if suggestionsEnabled, kind == .text, let target {
            let before = target.contextBefore ?? ""
            let word = KeyboardTextEngine.currentWord(before: before)
            let start = KeyboardTextEngine.shouldCapitalize(before: before, mode: .sentences)
            if speller == nil { speller = Speller() }
            new = speller?.suggestions(word: word, sentenceStart: start, language: language) ?? []
        }
        guard new != suggestions else { return }
        suggestions = new
        onSuggestions?()
    }
}

/// DEBUG: logs the extension's phys_footprint (numbers only, never text).
/// `xcrun simctl spawn booted log show --predicate 'subsystem == "com.silenthelp.app.keyboard"'`
enum KeyboardMemory {
    private static let logger = Logger(subsystem: "com.silenthelp.app.keyboard", category: "memory")

    static func footprintMB() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    /// Returns free malloc pages to the system (they still count toward the
    /// footprint until then).
    static func relieve() { malloc_zone_pressure_relief(nil, 0) }

    static func log(_ event: String) {
        #if DEBUG
        let f = footprintMB()
        logger.notice("footprint \(event, privacy: .public) now=\(f.now, format: .fixed(precision: 1), privacy: .public)MB peak=\(f.peak, format: .fixed(precision: 1), privacy: .public)MB")
        #endif
    }
}
#endif
