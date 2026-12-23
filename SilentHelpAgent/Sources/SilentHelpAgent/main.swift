//
//  SilentHelp Agent — native macOS background monitor (prototype)
//  ==============================================================
//  A menu-bar (accessory) app that:
//    1. Reads the FOCUSED text field of whatever app you're in, via the
//       macOS Accessibility API (AXUIElement). Native apps (Messages, Notes,
//       Mail) expose this well; Electron apps (Discord) are hit-or-miss.
//    2. Sends that text to the local SilentHelp backend:
//         POST /api/scan   (Layer 1, instant, local)
//         POST /classify   (Layer 2, semantic) only if L1 matched
//    3. Pops up a native alert when a tier-3 crisis phrase fires or the
//       backend routes to a human.
//
//  PRIVACY: the agent reads only the currently focused field, keeps the text
//  in memory for one scan, and sends it to 127.0.0.1 (your machine). The
//  backend itself only forwards to the cloud for the L2 semantic check. Nothing
//  is persisted by the agent. Prototype only — review before any real use.
//
//  Requires: Accessibility permission (System Settings ▸ Privacy & Security ▸
//  Accessibility). The app requests it on launch.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Security
import Vision

// MARK: - Config
enum Config {
    static let localBackend = "http://127.0.0.1:5055"
    // Preference order for the hosted app: the real domain first, Render's
    // fallback second (still works while DNS propagates or if the domain lapses).
    static let hostedCandidates = ["https://silenthelp.org", "https://silenthelp.onrender.com"]
    /// The hosted app URL that actually answered at launch (for "Talk it through").
    static var hostedBackend = "https://silenthelp.org"
    /// Resolved at launch: local backend if one is running (the developer's
    /// fully-on-device setup), else the hosted app (a friend's install).
    /// Manual override: put a URL in ~/Library/Application Support/SilentHelp/backend.txt
    static var backend = localBackend
    static let pollSeconds: TimeInterval = 1.5   // how often we read the focused field
    static let minChars = 8                       // ignore very short text
    // After a popup, stay quiet. Short because popups now STACK: this only
    // debounces the same moment re-firing, it is not a gate on the next
    // distinct detection. (Was 90s, which suppressed every follow-up popup and
    // made stacking impossible.) Crisis hits bypass it entirely.
    static let cooldownSeconds: TimeInterval = 4
    static let ocrSeconds: TimeInterval = 1.2     // how often we OCR the screen
    static let ocrCooldown: TimeInterval = 15     // quiet window after an OCR-driven popup
                                                  // (crisis hits BYPASS the cooldown)
    static let samePhraseSeconds: TimeInterval = 120  // same phrase stays quiet this long
    static let ocrMaxDim: CGFloat = 2400          // capture cap — Retina-scale so
                                                  // normal-size document text is
                                                  // big enough for OCR to read
}

// MARK: - Backend resolution (local first, then hosted candidates in order)
private func probe(_ base: String, timeout: TimeInterval) -> Bool {
    guard let url = URL(string: base + "/api/me") else { return false }
    var req = URLRequest(url: url)
    req.timeoutInterval = timeout
    let sem = DispatchSemaphore(value: 0)
    var up = false
    URLSession.shared.dataTask(with: req) { _, resp, _ in
        up = (resp as? HTTPURLResponse)?.statusCode == 200
        sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 0.5)
    return up
}

// The override file exists for local development (pointing the agent at a
// staging backend, etc.) — it was accepting ANY string starting with "http",
// including plain http://, with no allow-list. Every request built from
// Config.backend attaches the device pairing token (see Backend.post/get
// below), so a same-user write to this one file silently redirected all
// future captured text AND the token to an attacker-controlled host, possibly
// over cleartext. Restrict it to the known hosts, HTTPS only, loopback
// exempted since that's the documented local-dev case.
private func isAllowedBackendOverride(_ s: String) -> Bool {
    guard let url = URL(string: s), let host = url.host else { return false }
    if url.scheme == "http", host == "127.0.0.1" || host == "localhost" { return true }
    guard url.scheme == "https" else { return false }
    let allowedHosts: Set<String> = ["silenthelp.org", "silenthelp.onrender.com"]
    return allowedHosts.contains(host)
}

func resolveBackend() {
    // Pick the hosted app first (silenthelp.org, else the Render fallback) so
    // "Talk it through" always opens something real.
    for candidate in Config.hostedCandidates where probe(candidate, timeout: 4) {
        Config.hostedBackend = candidate
        break
    }
    // 1. Explicit override file wins for DETECTION traffic — but only to a
    //    known host, never an arbitrary attacker-named one.
    let cfgPath = (NSString(string: "~/Library/Application Support/SilentHelp/backend.txt")).expandingTildeInPath
    if let s = try? String(contentsOfFile: cfgPath, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), isAllowedBackendOverride(s) {
        Config.backend = s
        shLog("backend from config file: \(s)")
        return
    }
    // 2. If this agent is PAIRED to a hosted account, always post to the hosted
    //    backend. "A server happens to be listening on 127.0.0.1:5055" is not
    //    evidence the user wants local — during development a dev server ran on
    //    the same Mac as a paired agent, so a week of real behavioral data went
    //    into a throwaway local database while silenthelp.org's analytics stayed
    //    (correctly) empty. Pairing is an explicit statement of intent; an open
    //    port is not.
    if DeviceAuth.isPaired {
        Config.backend = Config.hostedBackend
        shLog("backend resolved: \(Config.backend) (paired → hosted, ignoring any local server)")
        return
    }
    // 3. Unpaired: fall back to a local backend if one is running (the
    //    developer's fully-on-device setup), else the hosted app.
    let localUp = probe(Config.localBackend, timeout: 1.5)
    Config.backend = localUp ? Config.localBackend : Config.hostedBackend
    shLog("backend resolved: \(Config.backend) (unpaired; local up: \(localUp), hosted: \(Config.hostedBackend))")
}

// MARK: - Diagnostic log (/tmp/silenthelp-agent.log)
func shLog(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "\(ts)  \(msg)\n"
    let path = "/tmp/silenthelp-agent.log"
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile(); fh.write(Data(line.utf8)); fh.closeFile()
    } else {
        try? line.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

// MARK: - Backend client
struct Decision {
    let tier3: Bool
    let matched: Bool
    let routeToHuman: Bool
    let level: String
}

// MARK: - Keychain (minimal generic-password wrapper)
//
// Just enough of the Keychain Services C API to store one small string
// per (service, account) — no third-party dependency needed for this.
enum KeychainStore {
    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(service: String, account: String, value: String) {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // Overwrite cleanly: delete any existing item, then add the new one —
        // simpler and just as correct as an update-or-add branch for a value
        // this small and infrequently written.
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Device pairing
//
// The hosted backend (silenthelp.org) can't tell "this Mac" from any other
// remote client, so without a credential its /api/monitor calls were being
// recorded as anonymous and discarded — the agent could run forever and the
// dashboard would stay empty. The pairing code from Settings -> Mac Agent is
// that credential: paste it once, it's stored in the Keychain (not
// UserDefaults — that's a plaintext plist any other process running as this
// user could read), and every request after that carries it so the backend
// can attribute behavioral data to the account.
enum DeviceAuth {
    // The pairing token authenticates every request to the hosted backend —
    // it's a bearer credential, not a preference. UserDefaults writes to a
    // plaintext plist any other process running as this user can read
    // (`defaults read`); the Keychain is what macOS provides specifically for
    // secrets like this, with real access control instead of a plain file.
    private static let service = "org.silenthelp.agent.device-token"
    private static let account = "device-token"

    static var token: String? {
        get { KeychainStore.read(service: service, account: account) }
        set {
            if let newValue {
                KeychainStore.write(service: service, account: account, value: newValue)
            } else {
                KeychainStore.delete(service: service, account: account)
            }
        }
    }

    static var isPaired: Bool { !(token ?? "").isEmpty }

    /// Opens the pairing page on whichever backend is already resolved
    /// (hosted in production; local during development). The browser is
    /// already signed in there — no code to generate, copy, or paste. The
    /// page itself redirects into silenthelp://pair?token=... (see
    /// `application(_:open:)` below), which is what actually stores it.
    ///
    /// This replaces the old flow: Settings → Mac Agent → Generate pairing
    /// code → copy a long random string → NSAlert text field → paste. That
    /// was real friction (easy to mistype, a token sitting exposed on
    /// screen/clipboard) for something that should be one click since the
    /// user is, by definition, already logged in on this same Mac.
    static func promptAndStore() {
        guard let url = URL(string: Config.hostedBackend + "/pair-agent") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Called from application(_:open:) when macOS routes a
    /// silenthelp://pair?token=... URL to this app (the browser page at
    /// /pair-agent issues the token server-side, then redirects here).
    static func completePairing(from url: URL) -> Bool {
        guard url.scheme == "silenthelp", url.host == "pair" else { return false }
        guard let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "token" })?.value,
            !token.isEmpty else { return false }
        Self.token = token
        return true
    }

    static func disconnect() { token = nil }
}

enum Backend {
    /// One call: runs L1+L2, RECORDS the event for trend gating, returns the
    /// gating decision. The running SilentHelp app polls /api/gating and surfaces
    /// the same gentle/urgent screens — so the agent drives the real UI too.
    static func monitor(_ text: String, _ done: @escaping ([String: Any]?) -> Void) {
        // OCR and the focused-field reader can both see the same writing.
        // /api/monitor records an event on every accepted post, so a repeat
        // inside the quiet window asks /classify instead. That returns the
        // same verdict and records nothing.
        if RepeatGuard.claimMonitor(text) {
            shLog("monitor skipped record (same text already submitted)")
            post("/classify", ["message": text], done)
            return
        }
        post("/api/monitor", ["text": text], done)
    }

    /// Layer 1 only — instant local keyword scan (~15ms, no model). Used for the
    /// OCR screen path so detection is immediate and high-precision.
    static func scan(_ text: String, _ done: @escaping ([String: Any]?) -> Void) {
        post("/api/scan", ["text": text], done)
    }

    /// Layer 3 — behavioral signals (no text). Posts the computed rhythm to the
    /// backend so the dashboard / findings reflect real on-device behavior.
    static func log(_ signals: [String: Any]) {
        post("/api/behavioral/log", signals) { _ in }
    }

    /// Per-app foreground seconds — opt-in only (see AppUsageTracker). The
    /// server independently re-checks the toggle before storing anything.
    static func logAppUsage(_ appSeconds: [String: Double]) {
        post("/api/app_usage/log", ["apps": appSeconds]) { _ in }
    }

    static func get(_ path: String, _ done: @escaping ([String: Any]?) -> Void) {
        guard let url = URL(string: Config.backend + path) else { done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        if let t = DeviceAuth.token { req.setValue(t, forHTTPHeaderField: "X-Device-Token") }
        URLSession.shared.dataTask(with: req) { d, _, _ in
            guard let d, let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { done(nil); return }
            done(json)
        }.resume()
    }

    private static func post(_ path: String, _ body: [String: Any], _ done: @escaping ([String: Any]?) -> Void) {
        guard let url = URL(string: Config.backend + path),
              let data = try? JSONSerialization.data(withJSONObject: body) else { done(nil); return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Proves which account this device belongs to on a hosted deployment,
        // where "request came from this Mac" (127.0.0.1) doesn't hold — see
        // DeviceAuth above. A no-op when running fully local / unpaired.
        if let t = DeviceAuth.token { req.setValue(t, forHTTPHeaderField: "X-Device-Token") }
        req.httpBody = data
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { d, _, _ in
            guard let d, let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { done(nil); return }
            done(json)
        }.resume()
    }
}

// MARK: - Accessibility reader
enum AXReader {
    /// Read the text of the currently focused UI element across the whole system.
    static func focusedText() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        let el = element as! AXUIElement

        // Prefer the full value; fall back to selected text.
        for attr in [kAXValueAttribute, kAXSelectedTextAttribute] {
            var v: AnyObject?
            if AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success,
               let s = v as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
        }
        return nil
    }
}

// MARK: - Repeat guard
// One settled phrase can be seen by the focused-field reader, OCR, and the
// gating poll. Remember the normalized text and the last popup so the same
// moment does not stack or fire again while it is still on screen.
enum RepeatGuard {
    static let window: TimeInterval = Config.samePhraseSeconds
    private static let lock = NSLock()
    private static var scans: [String: Date] = [:]
    private static var monitors: [String: Date] = [:]
    private static var lastPopupAt = Date.distantPast
    private static var lastSurfacedText = ""

    /// Lowercase, drop punctuation, collapse all whitespace (including
    /// non-breaking spaces). OCR re-reads of the same writing often differ
    /// only by punctuation or spacing.
    static func normalize(_ text: String) -> String {
        let lowered = text.precomposedStringWithCompatibilityMapping.lowercased()
        let stripped = String(lowered.map { ch -> Character in
            if ch.isWhitespace { return " " }
            if ch.isPunctuation || ch.isSymbol { return " " }
            return ch
        })
        return stripped.split(separator: " ").joined(separator: " ")
    }

    /// Same writing seen through two readers (focused field vs OCR of the
    /// window around it), where `previous` was seen/surfaced first and
    /// `current` is the new reading.
    ///  - equal after normalization -> same moment;
    ///  - `current` is contained in `previous` -> same moment (the field text
    ///    sits inside the OCR of the window that already surfaced);
    ///  - `previous` is contained in `current` -> same moment only if the
    ///    extra text is small window chrome (<= 24 chars and <= 4 words).
    /// Plain containment either way was too loose: a new, longer message that
    /// includes an earlier phrase ("... and i want to kill myself") is a
    /// different moment and must still be checked and recorded.
    static func sameMoment(previous: String, current: String) -> Bool {
        if previous.isEmpty || current.isEmpty { return false }
        if previous == current { return true }
        guard current.count >= 8, previous.count >= 8 else { return false }
        if previous.contains(current) { return true }
        if current.contains(previous) {
            guard let r = current.range(of: previous) else { return false }
            let extra = (current[..<r.lowerBound] + " " + current[r.upperBound...])
            let extraChars = extra.filter { !$0.isWhitespace }.count
            let extraWords = extra.split(separator: " ").count
            return extraChars <= 24 && extraWords <= 4
        }
        return false
    }

    /// OCR jitter: same length ballpark and at most a couple of character edits.
    static func nearDuplicate(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let la = Array(a), lb = Array(b)
        let budget = max(1, min(3, max(la.count, lb.count) / 25))
        if abs(la.count - lb.count) > budget { return false }
        if la.isEmpty || lb.isEmpty { return false }
        var prev = Array(0...lb.count)
        for i in 1...la.count {
            var cur = [i] + Array(repeating: 0, count: lb.count)
            for j in 1...lb.count {
                let cost = la[i-1] == lb[j-1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j-1] + 1, prev[j-1] + cost)
            }
            prev = cur
        }
        return prev[lb.count] <= budget
    }

    static func scannedRecently(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        guard let seen = scans[normalize(text)] else { return false }
        return Date().timeIntervalSince(seen) < window
    }

    static func rememberScan(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        scans[normalize(text)] = Date()
    }

    /// Atomically decide whether this monitor submission repeats a recent one.
    /// If it does not, it is remembered here, so two readers submitting the
    /// same writing at the same moment cannot both record it.
    static func claimMonitor(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        let current = normalize(text)
        guard !current.isEmpty else { return false }
        for (seen, at) in monitors where Date().timeIntervalSince(at) < window {
            if sameMoment(previous: seen, current: current) { return true }
        }
        monitors[current] = Date()
        return false
    }

    static func monitoredRecently(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        let current = normalize(text)
        guard !current.isEmpty else { return false }
        for (seen, at) in monitors where Date().timeIntervalSince(at) < window {
            if sameMoment(previous: seen, current: current) { return true }
        }
        return false
    }

    static func popupRecently() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastPopupAt) < window
    }

    static func notePopup() {
        lock.lock(); defer { lock.unlock() }
        lastPopupAt = Date()
    }

    static func noteSurfacedText(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        lastSurfacedText = normalize(text)
    }

    /// True when this text is the same writing that already caused a popup.
    static func overlapsLastSurface(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(lastPopupAt) < window, !lastSurfacedText.isEmpty else { return false }
        let current = normalize(text)
        guard !current.isEmpty else { return false }
        return sameMoment(previous: lastSurfacedText, current: current)
    }

    private static func pruneLocked() {
        let cutoff = Date().addingTimeInterval(-window)
        scans = scans.filter { $0.value >= cutoff }
        monitors = monitors.filter { $0.value >= cutoff }
    }
}

// MARK: - Snooze ("ignore for a while")
// User-controlled quiet period: no scanning-driven popups until it expires.
// Set from the popup's "Ignore 1h / 2h" buttons or the menu-bar items.
enum Snooze {
    static var until = Date.distantPast
    static var isActive: Bool { Date() < until }
    static func set(hours: Double) {
        until = Date().addingTimeInterval(hours * 3600)
        shLog("SNOOZE until \(ISO8601DateFormatter().string(from: until))")
    }
    static func clear() { until = Date.distantPast; shLog("SNOOZE cleared") }
}

// MARK: - Popup
final class Popup {
    static let shared = Popup()
    /// Every popup currently on screen, oldest first. Notifications STACK:
    /// a new detection slides in above the previous ones instead of replacing
    /// them, so several moments in a row are all visible and each can be
    /// actioned or dismissed on its own.
    private var panels: [NSPanel] = []
    private var lastShowAt = Date.distantPast
    /// Cap the stack so a burst can never wallpaper the screen; past this the
    /// oldest is retired to make room for the newest.
    private let maxStack = 5
    private let stackGap: CGFloat = 10

    func show(title: String, message: String, crisis: Bool) {
        DispatchQueue.main.async { self._show(title: title, message: message, crisis: crisis) }
    }

    private func _show(title: String, message: String, crisis: Bool) {
        // Drop panels the user already closed.
        panels.removeAll { !$0.isVisible }
        // Exact same text already on screen → don't duplicate it.
        if panels.contains(where: { ($0.identifier?.rawValue ?? "") == title + message }) { return }
        // Stack full → retire the oldest to make room.
        while panels.count >= maxStack {
            panels.removeFirst().close()
        }
        lastShowAt = Date()
        RepeatGuard.notePopup()

        // Match the SilentHelp web notification card:
        // white dot + SILENTHELP, body copy, then three pills —
        // Talk it through (solid white) · Ignore 1h · Dismiss.
        let w: CGFloat = 400
        let pad: CGFloat = 22
        let innerW = w - pad * 2
        let btnH: CGFloat = 40
        let brandH: CGFloat = 18

        let bodyText = message.isEmpty
            ? "Hey — that sounded heavy. You don't have to carry it alone tonight. Want to talk it through?"
            : message

        let body = NSTextField(wrappingLabelWithString: bodyText)
        body.font = .systemFont(ofSize: 15, weight: .regular)
        body.textColor = NSColor(white: 0.92, alpha: 1)
        body.preferredMaxLayoutWidth = innerW
        let bH = max(44, body.sizeThatFits(NSSize(width: innerW, height: .greatestFiniteMagnitude)).height)

        let brandRowH: CGFloat = 24
        let gapBrandBody: CGFloat = 14
        let gapBodyBtns: CGFloat = 18
        let total = pad + brandRowH + gapBrandBody + bH + gapBodyBtns + btnH + pad

        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: total))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1).cgColor
        // Subtle top-to-bottom dark card like the mock (#1a1a1a → #121212)
        let fill = CAGradientLayer()
        fill.colors = [
            NSColor(calibratedWhite: 0.102, alpha: 1).cgColor,
            NSColor(calibratedWhite: 0.071, alpha: 1).cgColor
        ]
        fill.frame = content.bounds
        content.layer?.insertSublayer(fill, at: 0)
        content.layer?.cornerRadius = 16
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        content.layer?.masksToBounds = true

        // Brand: white dot + SILENTHELP
        let dot = NSView(frame: NSRect(x: pad, y: total - pad - 10, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.white.cgColor
        dot.layer?.cornerRadius = 5

        let brand = NSTextField(labelWithString: "SILENTHELP")
        brand.font = .systemFont(ofSize: 12, weight: .bold)
        brand.textColor = .white
        brand.frame = NSRect(x: pad + 18, y: total - pad - brandH, width: innerW - 18, height: brandH)

        body.frame = NSRect(x: pad, y: pad + btnH + gapBodyBtns, width: innerW, height: bH)

        func pill(title: String, x: CGFloat, width: CGFloat, primary: Bool, action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .inline
            b.isBordered = false
            b.wantsLayer = true
            b.frame = NSRect(x: x, y: pad, width: width, height: btnH)
            b.layer?.cornerRadius = btnH / 2
            b.layer?.masksToBounds = true
            if primary {
                b.layer?.backgroundColor = NSColor.white.cgColor
                b.contentTintColor = .black
                b.font = .systemFont(ofSize: 13, weight: .semibold)
                if let cell = b.cell as? NSButtonCell {
                    cell.backgroundColor = .white
                }
                b.attributedTitle = NSAttributedString(string: title, attributes: [
                    .foregroundColor: NSColor.black,
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
                ])
            } else {
                b.layer?.backgroundColor = NSColor.clear.cgColor
                b.layer?.borderWidth = 1
                b.layer?.borderColor = NSColor(white: 1, alpha: 0.28).cgColor
                b.attributedTitle = NSAttributedString(string: title, attributes: [
                    .foregroundColor: NSColor.white,
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium)
                ])
            }
            return b
        }

        let talkW = max(130, innerW * 0.42)
        let sideW = (innerW - talkW - 16) / 2
        let talk = pill(title: crisis ? "Get support" : "Talk it through",
                        x: pad, width: talkW, primary: true, action: #selector(openChat(_:)))
        talk.keyEquivalent = "\r"
        let ignore = pill(title: "Ignore 1h", x: pad + talkW + 8, width: sideW, primary: false, action: #selector(ignore1h))
        let dismiss = pill(title: "Dismiss", x: pad + talkW + 8 + sideW + 8, width: sideW, primary: false, action: #selector(close(_:)))

        // Keep Ignore 2h available via menu bar; card matches the product mock (1h only).
        content.addSubview(dot)
        content.addSubview(brand)
        content.addSubview(body)
        content.addSubview(talk)
        content.addSubview(ignore)
        content.addSubview(dismiss)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: total),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.contentView = content
        panel.identifier = NSUserInterfaceItemIdentifier(title + message)

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            var y = f.maxY - total - 22
            for p in panels { y -= p.frame.height + stackGap }
            if y < f.minY + 22 {
                if !panels.isEmpty { panels.removeFirst().close() }
                y = f.maxY - total - 22
                for p in panels { y -= p.frame.height + stackGap }
            }
            panel.setFrameOrigin(NSPoint(x: f.maxX - w - 22, y: y))
        }
        panel.orderFrontRegardless()
        panels.append(panel)
        NSSound(named: "Glass")?.play()
        shLog("POPUP shown crisis=\(crisis) stack=\(panels.count)")
    }

    /// Re-flow the stack after one is dismissed, so no gap is left behind.
    private func restack() {
        panels.removeAll { !$0.isVisible }
        guard let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        var y = f.maxY - 22
        for p in panels {
            y -= p.frame.height
            p.setFrameOrigin(NSPoint(x: f.maxX - p.frame.width - 22, y: y))
            y -= stackGap
        }
    }

    @objc private func openChat(_ sender: Any?) {
        // Always open the HOSTED app for the human-facing chat — a localhost
        // page means nothing to whoever is sitting at the popup. Detection
        // still talks to Config.backend (local when available, private).
        if let url = URL(string: Config.hostedBackend + "/chat") { NSWorkspace.shared.open(url) }
        close(sender)
    }
    // Snoozing silences everything for a while, so it clears the whole stack —
    // leaving older popups on screen after "Ignore 2h" would contradict itself.
    @objc private func ignore1h() { Snooze.set(hours: 1); closeAll() }
    @objc private func ignore2h() { Snooze.set(hours: 2); closeAll() }
    /// Close only the popup whose button was clicked, then re-flow the rest.
    /// The buttons all target this shared object, so the sender's window is the
    /// only way to know WHICH popup the user acted on — closing `panels.last`
    /// would dismiss the wrong one when several are stacked.
    @objc private func close(_ sender: Any?) {
        if let w = (sender as? NSView)?.window {
            panels.removeAll { $0 === w }
            w.close()
        } else {
            panels.forEach { $0.close() }
            panels.removeAll()
        }
        restack()
    }

    /// Dismiss every popup at once (used by the snooze actions).
    private func closeAll() {
        panels.forEach { $0.close() }
        panels.removeAll()
    }
}

// MARK: - Monitor
final class Monitor {
    private var timer: Timer?
    private var lastScanned = ""
    private var quietUntil = Date.distantPast
    private var crisisQuietUntil = Date.distantPast   // crisis re-pop limiter
    private(set) var lastApp = ""

    // "Wait till the user sends" — don't react mid-typing. We only scan text
    // once it has STOPPED changing (the user paused or sent), not on every
    // keystroke. `pending` holds the last-seen text and when it first appeared.
    private var pending = ""
    private var pendingSince = Date.distantPast
    private let settleSeconds: TimeInterval = 1.1   // pause that counts as "done"

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Config.pollSeconds, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        guard !Snooze.isActive else { return }
        guard let text = AXReader.focusedText() else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Config.minChars else { pending = ""; return }

        // Still typing? Text changed since last tick → reset the settle timer.
        if trimmed != pending {
            pending = trimmed
            pendingSince = Date()
            return
        }
        // Text unchanged but hasn't settled long enough yet → keep waiting.
        guard Date().timeIntervalSince(pendingSince) >= settleSeconds else { return }
        // Settled, and not already scanned → this is a completed message.
        guard trimmed != lastScanned else { return }
        // Same field text coming back after a focus change must not count as a
        // new message. The window matches the OCR same-phrase quiet period.
        guard !RepeatGuard.scannedRecently(trimmed) else {
            lastScanned = trimmed
            shLog("  -> suppressed (same text already scanned)")
            return
        }
        lastScanned = trimmed
        RepeatGuard.rememberScan(trimmed)
        lastApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "an app"

        Backend.monitor(trimmed) { [weak self] res in
            guard let self, let res else { return }
            let l1 = res["l1"] as? [String: Any] ?? [:]
            let action = res["action"] as? [String: Any] ?? [:]
            let gating = res["gating"] as? [String: Any] ?? [:]
            let judgment = res["judgment"] as? [String: Any] ?? [:]

            _ = action; _ = gating
            let tier3 = l1["tier3"] as? Bool ?? false
            // The backend read the CONTEXT (joke vs genuine) and set the popup
            // policy. Under popup_policy="everything" every detection surfaces:
            // urgent = crisis/high · gentle = moderate AND low · none = nothing
            // detected (jokes, benign text) — those never surface.
            let surface = judgment["surface"] as? String ?? "none"

            // Popups STACK, so the post-popup quiet window only needs to stop a
            // single message from firing twice — not to block the next distinct
            // detection. A 90s gate would mean the second, third, ... moments
            // never appear at all, which is the opposite of stacking.
            // Log EVERY decision (not just the ones that pop) so the log is a
            // complete record of what was detected and why it did or did not
            // surface. Level/category only — never the text itself.
            let lvl = l1["level_name"] as? String ?? "?"
            let cats = (l1["categories"] as? [String] ?? []).joined(separator: ",")
            let quiet = Date() < self.quietUntil
            shLog("SCAN level=\(lvl) cats=[\(cats)] tier3=\(tier3) surface=\(surface) quiet=\(quiet)")

            if surface == "urgent" || tier3 {
                guard Date() >= self.crisisQuietUntil else {
                    shLog("  -> suppressed (crisis cooldown)"); return
                }
                if RepeatGuard.overlapsLastSurface(self.lastScanned) {
                    shLog("  -> suppressed (same moment already surfaced)"); return
                }
                self.crisisQuietUntil = Date().addingTimeInterval(30)
                self.fire(crisis: true)
            } else if surface == "gentle" && !quiet {
                if RepeatGuard.overlapsLastSurface(self.lastScanned) {
                    shLog("  -> suppressed (same moment already surfaced)"); return
                }
                self.fire(crisis: false)
            } else if surface == "gentle" {
                shLog("  -> suppressed (debounce, \(Int(Config.cooldownSeconds))s)")
            } else {
                shLog("  -> no popup (nothing detected)")
            }
        }
    }

    private func fire(crisis: Bool) {
        RepeatGuard.noteSurfacedText(lastScanned)
        quietUntil = Date().addingTimeInterval(Config.cooldownSeconds)
        if crisis {
            Popup.shared.show(
                title: "SilentHelp — let’s loop someone in",
                message: "Something you just wrote suggests you’re in real pain. You don’t have to carry it alone. If it’s urgent, call or text 988.",
                crisis: true)
        } else {
            Popup.shared.show(
                title: "SilentHelp noticed something",
                message: "Hey — that sounded heavy. You don't have to carry it alone tonight. Want to talk it through?",
                crisis: false)
        }
    }
}

// MARK: - ScreenReader (OCR — works in ANY app/browser, incl. Google Docs)
//
// Captures the screen on-device (ScreenCaptureKit), runs Apple's Vision text
// recognition over it, and feeds the recognized text to the detection backend.
// Because it reads pixels, it sees text that the Accessibility API can't —
// canvas editors like Google Docs, Notion, Figma, and any browser. The image
// and text never leave the machine (only the local backend is contacted).
@available(macOS 14.0, *)
final class ScreenReader {
    private var timer: Timer?
    private var lastText = ""
    private var quietUntil = Date.distantPast
    private var busy = false
    // Re-fire guard: the SAME detected phrase can't pop again for 2 minutes,
    // and not while that phrase is still in the OCR text. Crisis text sitting
    // on screen must not re-pop on every OCR pass.
    private var lastPopPhrase = ""
    private var lastPopAt = Date.distantPast

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Config.ocrSeconds, repeats: true) { [weak self] _ in
            guard let self, !self.busy else { return }
            Task { await self.tick() }
        }
    }

    private func tick() async {
        guard !Snooze.isActive else { return }
        // No Screen Recording permission → do NOT attempt capture. Every failed
        // attempt makes macOS re-show the permission dialog — that's the
        // "asking again and again" spam. We wait silently; the menu-bar icon
        // shows the missing permission instead.
        guard CGPreflightScreenCaptureAccess() else { return }
        // NOTE: we keep scanning during the post-popup cooldown — handle() only
        // MUTES non-crisis popups in that window. A crisis always breaks through.
        // Never OCR our own agent's UI.
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.silenthelp.agent" { return }
        busy = true
        defer { busy = false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let cfg = SCStreamConfiguration()
            cfg.showsCursor = false
            var image: CGImage
            // Prefer the FRONTMOST WINDOW (the app you're actually typing in, e.g.
            // the Google Doc) — far less noise than the whole screen.
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               let win = content.windows.first(where: {
                   $0.owningApplication?.processID == pid && $0.isOnScreen
                   && $0.frame.width > 200 && $0.frame.height > 200 }) {
                // Window frames are in POINTS — capture at 2x (Retina) so 12pt
                // text is ~24px tall and OCR can actually read it.
                let sc = min(2.0, Config.ocrMaxDim / max(win.frame.width, win.frame.height))
                cfg.width = max(1, Int(win.frame.width * sc))
                cfg.height = max(1, Int(win.frame.height * sc))
                let filter = SCContentFilter(desktopIndependentWindow: win)
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            } else if let display = content.displays.first {
                let sc = min(2.0, Config.ocrMaxDim / CGFloat(max(display.width, display.height)))
                cfg.width = max(1, Int(CGFloat(display.width) * sc))
                cfg.height = max(1, Int(CGFloat(display.height) * sc))
                // Exclude our OWN windows — the popup shows the detected phrase
                // and must never be read back as a fresh detection.
                let mine = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingWindows: mine)
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            } else { return }
            shLog("OCR captured \(image.width)x\(image.height)")
            recognize(image)
        } catch {
            shLog("OCR capture FAILED (likely Screen Recording not granted): \(error.localizedDescription)")
        }
    }

    private func recognize(_ cgImage: CGImage) {
        let request = VNRecognizeTextRequest { [weak self] req, _ in
            guard let self,
                  let results = req.results as? [VNRecognizedTextObservation] else { return }
            let text = results.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            self.handle(text)
        }
        request.recognitionLevel = .accurate   // reads normal document text reliably
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.006   // don't skip regular-size text
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
    }

    private func handle(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 4000 { text = String(text.prefix(4000)) }
        // Was a hardcoded 14 with no justification — stricter than the field-
        // reading path's Config.minChars (8) for no reason, and high enough to
        // silently drop short, severe phrases: "I want to die" is 13
        // characters and never reached Backend.scan at all. Matched to the
        // same threshold used everywhere else.
        let normalizedText = RepeatGuard.normalize(text)
        // Skip unchanged screens, including OCR jitter (a character or two of
        // recognition noise) that used to look like new text every pass.
        guard text.count >= Config.minChars,
              !(normalizedText == lastText || RepeatGuard.nearDuplicate(normalizedText, lastText)) else { return }
        lastText = normalizedText

        // Don't scan our OWN web app's screen — the dashboard/chat contain the
        // very phrases we detect, which caused popup feedback loops that ate
        // the cooldown and made real apps look "not detected".
        if text.contains("SilentHelp") &&
           (text.contains("Coping Chat") || text.contains("Mental Battery")
            || text.contains("Surface conditions") || text.contains("Moments")) {
            return
        }

        // Two-stage detection with CONTEXT:
        //   1. Instant local keyword scan finds candidates (~15ms).
        //   2. Explicit tier-3 crisis pops immediately. Anything softer goes to
        //      the semantic layer, which reads intent — "jump on a trampoline"
        //      and "this is killing me 😂" die there; real distress comes back
        //      as gentle/urgent.
        Backend.scan(text) { [weak self] res in
            guard let self, let res else { return }
            let tier3 = res["tier3"] as? Bool ?? false
            let level = res["level"] as? Int ?? 0
            guard level >= 1 else { return }

            // Pull the exact phrase that matched, to show in the popup.
            //
            // Whole-screen OCR routinely matches several phrases at once (a
            // crisis line in one window, everyday stress in another). `hits` is
            // ordered by database, not severity, so hits.first can be a level-1
            // phrase even when tier-3 fired — which would tell someone we
            // detected a crisis and then quote unrelated text at them. When
            // tier-3 is what triggered this popup, quote the tier-3 hit.
            let hits = res["hits"] as? [[String: Any]] ?? []
            let tier3Phrase = hits.first { ($0["tier"] as? String) == "3" }?["phrase"] as? String
            let phrase = (tier3 ? (tier3Phrase ?? hits.first?["phrase"] as? String)
                                : hits.first?["phrase"] as? String) ?? ""

            // Same phrase still on screen? One popup, not one per OCR pass.
            // The previous 40s window was shorter than the 2-minute comment, so
            // a phrase that stayed visible popped again about once a minute.
            let normalizedPhrase = RepeatGuard.normalize(phrase)
            let phraseStillVisible = !normalizedPhrase.isEmpty
                && RepeatGuard.normalize(text).contains(normalizedPhrase)
            if !normalizedPhrase.isEmpty && RepeatGuard.nearDuplicate(normalizedPhrase, RepeatGuard.normalize(self.lastPopPhrase))
                && (phraseStillVisible || Date() < self.lastPopAt.addingTimeInterval(Config.samePhraseSeconds)) {
                return
            }
            if RepeatGuard.overlapsLastSurface(text) {
                shLog("OCR skipped (same moment already surfaced)")
                return
            }

            if !tier3 {
                // Not explicit crisis — ask the semantic layer what it MEANS.
                if Date() < self.quietUntil { return }
                Backend.monitor(text) { [weak self] mres in
                    guard let self, let mres else { return }
                    let judgment = mres["judgment"] as? [String: Any] ?? [:]
                    let surface = judgment["surface"] as? String ?? "none"
                    let riskLevel = judgment["risk_level"] as? String ?? "none"
                    guard surface != "none" else {
                        // Level/category only — never the matched text (see file header).
                        shLog("OCR candidate judged \(riskLevel) in context → no popup")
                        return
                    }
                    self.lastPopPhrase = phrase
                    self.lastPopAt = Date()
                    RepeatGuard.noteSurfacedText(text)
                    self.quietUntil = Date().addingTimeInterval(Config.ocrCooldown)
                    let crisis = surface == "urgent"
                    let title = crisis ? "SilentHelp — let's loop someone in"
                                       : "SilentHelp — a quiet check-in"
                    var message = crisis
                        ? "What you're writing sounds really heavy. You don't have to carry it alone. If it's urgent, call or text 988."
                        : "Looks like a lot on you right now. Want to take a breath together?"
                    if !phrase.isEmpty { message += "\n\nNoticed: \u{201C}\(phrase)\u{201D}" }
                    // The popup itself (above) is allowed to show the phrase to the
                    // person it's FOR — the log is a diagnostic file that can outlive
                    // this moment (crash reports, /tmp backups), so it gets level/
                    // category only, never the text.
                    shLog("OCR \(riskLevel) confirmed in context → popup (crisis=\(crisis))")
                    Popup.shared.show(title: title, message: message, crisis: crisis)
                }
                return
            }

            // Explicit tier-3 crisis: no waiting, no second-guessing.
            self.lastPopPhrase = phrase
            self.lastPopAt = Date()
            RepeatGuard.noteSurfacedText(text)
            self.quietUntil = Date().addingTimeInterval(Config.ocrCooldown)

            var message = "Something you wrote matched a crisis signal. You don't have to carry it alone. If it's urgent, call or text 988."
            if !phrase.isEmpty {
                message += "\n\nDetected: \u{201C}\(phrase)\u{201D}"
            }
            shLog("OCR tier-3 crisis → popup")
            Popup.shared.show(title: "SilentHelp — let's loop someone in", message: message, crisis: true)
        }
    }
}

// MARK: - Behavioral (Layer 3 — rhythm only, reads NO text)
final class Behavioral {
    // `started` never resets — active_minutes is a cumulative today-so-far
    // total, and the backend's own confidence ramp already smooths early noise
    // on that field. Everything else here is a RATE (tab-switches/hr, backspace
    // fraction, session length), and a rate needs a rolling window: not "since
    // the process launched" (an all-day average that can't reflect anything
    // happening right now), and not "since the last 45s report" either (a
    // single burst — three quick alt-tabs while multitasking normally — pegs
    // the reading at max every time that happens to land in a report). Instead,
    // each event is timestamped and a report only counts the last 15 minutes.
    private let windowSeconds: TimeInterval = 15 * 60
    private var switchTimes: [Date] = []
    private var keyTimes: [Date] = []       // total keystrokes in the window
    private var backTimes: [Date] = []      // backspace/delete keystrokes in the window
    private var lastSwitch = Date()
    private var longest: TimeInterval = 0   // longest gap between switches, THIS window
    private var lateMs: TimeInterval = 0, lastTick = Date()
    private let started = Date()
    private var keyMonitor: Any?

    /// Drop entries older than the rolling window so the arrays don't grow
    /// unbounded over a long-running session.
    private func trim(_ times: inout [Date], before cutoff: Date) {
        if let firstKept = times.firstIndex(where: { $0 >= cutoff }) {
            if firstKept > 0 { times.removeFirst(firstKept) }
        } else if !times.isEmpty {
            times.removeAll()
        }
    }

    func start() {
        // App switches = the "tab switching" signal at the OS level.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            self.switchTimes.append(now)
            self.longest = max(self.longest, now.timeIntervalSince(self.lastSwitch))
            self.lastSwitch = now
        }
        // Keystroke rhythm: we look only at the key CODE (count + backspaces),
        // never the characters. keyCode 51 = delete, 117 = forward-delete.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return }
            let now = Date()
            self.keyTimes.append(now)
            if e.keyCode == 51 || e.keyCode == 117 { self.backTimes.append(now) }
        }
        // Late-night accrual (cumulative today — this one IS meant to add up).
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date(); let dt = now.timeIntervalSince(self.lastTick); self.lastTick = now
            let h = Calendar.current.component(.hour, from: now)
            if h >= 0 && h < 5 { self.lateMs += dt }
        }
        // Report to the backend every 45s; each report looks at the trailing
        // 15-minute window, not just what happened since the last report.
        Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in self?.report() }
    }

    private func report() {
        let now = Date()
        let cutoff = now.addingTimeInterval(-windowSeconds)
        trim(&switchTimes, before: cutoff)
        trim(&keyTimes, before: cutoff)
        trim(&backTimes, before: cutoff)

        let activeMin = now.timeIntervalSince(started) / 60.0   // cumulative, today
        // Early in a fresh window (agent just launched, or just past a quiet
        // stretch) windowSeconds itself would overstate the elapsed time — use
        // whichever is shorter: the full window, or time since launch.
        let elapsedHr = max(min(windowSeconds, now.timeIntervalSince(started)) / 3600.0, 0.01)
        let tab = min(120.0, Double(switchTimes.count) / elapsedHr)
        let signals: [String: Any] = [
            "tab_switches": tab,
            "interruptions": tab * 0.7,
            "avg_session_min": switchTimes.isEmpty ? 50.0 : longest / 60.0,
            "backspace_rate": keyTimes.isEmpty ? 0.0 : Double(backTimes.count) / Double(keyTimes.count),
            "late_night_min": lateMs / 60.0,
            "active_minutes": activeMin,
        ]
        Backend.log(signals)
        longest = 0   // "longest gap between switches" resets to this window only
    }
}

// MARK: - Per-app usage (opt-in — see Settings -> Mac Agent -> "Track app
// usage" in the web app). Off by default: this is a more identifying signal
// than the rhythm-only behavioral data (which app, not just that a switch
// happened), so it needs an explicit choice, not silent inclusion in
// "behavioral" tracking.
final class AppUsageTracker {
    private var enabled = false
    private var currentApp: String?
    private var appStartedAt = Date()
    private var accumulated: [String: Double] = [:]   // app name -> seconds this report period
    private var observer: NSObjectProtocol?

    func start() {
        // Poll the toggle rather than requiring a relaunch to notice it — the
        // user can flip it in Settings while the agent keeps running.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refreshEnabled()
        }
        refreshEnabled()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.report() }
    }

    private func refreshEnabled() {
        Backend.get("/api/agent_prefs") { [weak self] json in
            guard let self else { return }
            let on = (json?["track_app_usage"] as? Bool) ?? false
            DispatchQueue.main.async {
                if on && !self.enabled { self.beginTracking() }
                if !on && self.enabled { self.stopTracking() }
            }
        }
    }

    private func beginTracking() {
        enabled = true
        currentApp = NSWorkspace.shared.frontmostApplication?.localizedName
        appStartedAt = Date()
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, self.enabled else { return }
            self.closeCurrentSpan()
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.currentApp = app?.localizedName
            self.appStartedAt = Date()
        }
    }

    private func stopTracking() {
        closeCurrentSpan()
        enabled = false
        currentApp = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        accumulated.removeAll()   // discard, don't send — tracking was just turned off
    }

    /// Credit the time spent in whatever app was frontmost, up to now.
    private func closeCurrentSpan() {
        guard enabled, let app = currentApp else { return }
        let secs = Date().timeIntervalSince(appStartedAt)
        if secs > 0 { accumulated[app, default: 0] += secs }
    }

    private func report() {
        guard enabled else { return }
        closeCurrentSpan()
        appStartedAt = Date()   // the still-open span continues into the next period
        guard !accumulated.isEmpty else { return }
        let toSend = accumulated
        accumulated.removeAll()
        Backend.logAppUsage(toSend)
    }
}

// MARK: - App
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var connectMenuItem: NSMenuItem!
    private let monitor = Monitor()
    private let behavioral = Behavioral()
    private let screenReader = ScreenReader()
    private let appUsage = AppUsageTracker()
    private var lastUrgent = false
    private var lastGentle = false
    private var gatingBaselined = false   // first poll sets state, never pops
    private var monitoringStarted = false
    private var screenStarted = false

    /// The SilentHelp emblem sized for the menu bar. Loaded from the app
    /// bundle's Resources (menubar.png / @2x / @3x). isTemplate=true so the SH mark
    /// stays legible in both light and dark menu bars.
    static func menubarEmblem() -> NSImage? {
        let name = "menubar"
        var img: NSImage?
        if let path = Bundle.main.path(forResource: name, ofType: "png") {
            img = NSImage(contentsOfFile: path)
        }
        if img == nil { img = NSImage(named: name) }
        img?.size = NSSize(width: 20, height: 20)   // fits the ~22pt menu bar
        img?.isTemplate = true
        return img
    }

    /// Repaint the small status dot next to the emblem + the menu's status line.
    func setStatus() {
        let trusted = AXIsProcessTrusted()
        let screenOK = CGPreflightScreenCaptureAccess()
        let dot: String
        let line: String
        if Snooze.isActive {
            dot = " 💤"; line = "SilentHelp — paused"
        } else if !trusted {
            dot = " 🔴"; line = "⚠ Grant Accessibility in System Settings"
        } else if !screenOK {
            dot = " 🟡"; line = "⚠ Grant Screen Recording in System Settings"
        } else {
            dot = " 🟢"; line = "SilentHelp — watching over you"
        }
        statusItem?.button?.title = dot
        statusMenuItem?.title = line
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // menu-bar only, no dock icon
        resolveBackend()  // paired → hosted; else local if running, else hosted
        shLog("LAUNCH path=\(Bundle.main.bundlePath) ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess())")

        // Catches silenthelp:// pairing links (see handleGetURLEvent above).
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURLEvent(_:replyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))

        // Gatekeeper "app translocation": launched from a randomized quarantine
        // path (e.g. straight out of the Downloads zip). Permissions can NEVER
        // stick to that path — tell the user how to fix it instead of failing
        // silently forever.
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            shLog("TRANSLOCATED — asking user to move to /Applications")
            let a = NSAlert()
            a.messageText = "Move SilentHelp Agent to Applications first"
            a.informativeText = "macOS is running this copy from a temporary location, so permissions can't be saved.\n\n1. Quit this app.\n2. Drag SilentHelpAgent.app into the Applications folder (use Finder).\n3. Open it from Applications.\n\nThen Accessibility and Screen Recording will stick."
            a.addButton(withTitle: "Quit")
            a.runModal()
            NSApp.terminate(nil)
            return
        }

        // Needs no Accessibility/Screen Recording permission (just app-switch
        // notifications), and internally polls the opt-in toggle — safe to
        // start unconditionally; it's a no-op until the user turns it on.
        appUsage.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // The SilentHelp emblem in the menu bar, followed by a small colored
        // status dot (green=watching, yellow=needs Screen Recording, red=needs
        // Accessibility, 💤=snoozed). The dot keeps the at-a-glance status the
        // old text icon gave, since the emblem itself can't color-tint.
        if let btn = statusItem.button {
            btn.image = Self.menubarEmblem()
            btn.imagePosition = .imageLeft
        }
        setStatus()  // paints the status dot for the first time
        let menu = NSMenu()
        statusMenuItem = NSMenuItem(title: "SilentHelp — monitoring", action: nil, keyEquivalent: "")
        menu.addItem(statusMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Send test alert", action: #selector(testAlert), keyEquivalent: "t"))
        menu.addItem(NSMenuItem(title: "Open dashboard", action: #selector(openDash), keyEquivalent: "d"))
        menu.addItem(NSMenuItem(title: "Re-check permission", action: #selector(checkPerm), keyEquivalent: "p"))
        menu.addItem(.separator())
        connectMenuItem = NSMenuItem(title: DeviceAuth.isPaired ? "Disconnect account" : "Connect account…",
                                      action: #selector(toggleConnect), keyEquivalent: "c")
        menu.addItem(connectMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Ignore for 1 hour", action: #selector(snooze1h), keyEquivalent: "1"))
        menu.addItem(NSMenuItem(title: "Ignore for 2 hours", action: #selector(snooze2h), keyEquivalent: "2"))
        menu.addItem(NSMenuItem(title: "Resume monitoring", action: #selector(resumeNow), keyEquivalent: "r"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // The gating poll runs ALWAYS — even before Accessibility is granted — so
        // the running web app (or a demo moment) can surface the native popup.
        startGatingPoll()

        // Prompt only when actually needed — a granted user is never re-asked.
        // The trust poll flips the icon green the moment permission is toggled.
        let axTrusted = AXIsProcessTrusted()
        if !axTrusted { _ = requestAccessibility() }
        startTrustPoll()
        startScreen()                         // OCR screen reading (Screen Recording perm)
        // The explainer alert shows at most once per install, not every launch.
        let defaults = UserDefaults.standard
        if !axTrusted && !defaults.bool(forKey: "sh.axAlertShown") {
            defaults.set(true, forKey: "sh.axAlertShown")
            notifyPermission()
        }
    }

    /// Registered for the "silenthelp" URL scheme via CFBundleURLTypes in
    /// Info.plist (see make-app.sh). The browser's /pair-agent page issues a
    /// token for whoever is already signed in there, then redirects to
    /// silenthelp://pair?token=..., which macOS delivers here — completing
    /// the "Connect account…" flow with no code to type.
    ///
    /// NSApplicationDelegate's application(_:open:) is the file-opening
    /// callback (CFBundleDocumentTypes) and is unreliable for custom URL
    /// SCHEMES on plain AppKit apps — macOS actually delivers those as a
    /// kAEGetURL Apple Event, which is what a CFBundleURLTypes registration
    /// asks for. Handling that event directly is the correct, documented
    /// mechanism (this was verified against a live build: application(_:open:)
    /// alone never fired for a `open "silenthelp://..."` from the shell).
    @objc func handleGetURLEvent(_ event: NSAppleEventDescriptor, replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else { return }
        handlePairingCallback(url)
    }

    private func startScreen() {
        if screenStarted { return }
        screenStarted = true
        // Only ask if not already granted — never re-prompt a granted user.
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()    // prompts for Screen Recording once
        }
        screenReader.start()                  // ticks fail gracefully until granted
    }

    private func startTrustPoll() {
        setStatus()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let trusted = AXIsProcessTrusted()
            self.setStatus()  // emblem stays; the status dot + menu line update
            if trusted && !self.monitoringStarted {
                self.monitoringStarted = true
                self.monitor.start()
                self.behavioral.start()
                shLog("AX GRANTED → focused-field + behavioral monitoring started")
            }
        }
    }

    @objc private func testAlert() {
        Popup.shared.show(
            title: "SilentHelp is watching over you",
            message: "If you can read this, the popup works. Real check-ins appear here the moment something surfaces in what you're writing.",
            crisis: false)
    }

    private func startGatingPoll() {
        Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard !Snooze.isActive else { return }
            Backend.get("/api/gating") { g in
                guard let self, let g else { return }
                let urgent = g["urgent"] as? Bool ?? false
                let gentle = g["gentle"] as? Bool ?? false
                // First poll: adopt the current state WITHOUT popping — a gate
                // left "urgent" from earlier must not fire on every launch.
                if !self.gatingBaselined {
                    self.gatingBaselined = true
                    self.lastUrgent = urgent
                    self.lastGentle = gentle
                    return
                }
                if urgent && !self.lastUrgent {
                    // The field reader or OCR already opened a check-in for the
                    // event that flipped this gate. Do not stack a second card.
                    if !RepeatGuard.popupRecently() {
                        Popup.shared.show(
                            title: "SilentHelp — let's loop someone in",
                            message: "A pattern crossed a line we don't ignore. You don't have to carry it alone. If it's urgent, call or text 988.",
                            crisis: true)
                    }
                } else if gentle && !self.lastGentle {
                    if !RepeatGuard.popupRecently() {
                        Popup.shared.show(
                            title: "SilentHelp",
                            message: "Hey — that sounded heavy. You don't have to carry it alone tonight. Want to talk it through?",
                            crisis: false)
                    }
                }
                self.lastUrgent = urgent
                self.lastGentle = gentle
            }
        }
    }

    @discardableResult
    private func requestAccessibility() -> Bool {
        let opt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([opt: true] as CFDictionary)
    }

    private func notifyPermission() {
        let a = NSAlert()
        a.messageText = "Accessibility permission needed"
        a.informativeText = "Grant SilentHelp Agent access in System Settings ▸ Privacy & Security ▸ Accessibility, then quit and relaunch."
        a.addButton(withTitle: "Open Settings")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openDash() {
        // Always open the HOSTED dashboard, never Config.backend. Config.backend
        // auto-detects a local dev server at 127.0.0.1:5055 and prefers it when
        // one happens to be running (e.g. a developer testing locally) — that
        // silently sent a paired hosted-account user to "localhost" for
        // Dashboard, which is never what they want to see.
        if let url = URL(string: Config.hostedBackend + "/app") { NSWorkspace.shared.open(url) }
    }
    @objc private func toggleConnect() {
        if DeviceAuth.isPaired {
            DeviceAuth.disconnect()
            connectMenuItem.title = "Connect account…"
            resolveBackend()
        } else {
            // Opens the browser to /pair-agent; pairing itself completes
            // asynchronously when macOS routes the resulting silenthelp://pair
            // callback to handleGetURLEvent above — nothing to update here
            // yet, the menu item and backend refresh happen there instead.
            DeviceAuth.promptAndStore()
        }
    }
    /// The other half of connect: macOS calls this when the browser redirects
    /// to silenthelp://pair?token=... after /pair-agent issues one. Updates
    /// the same two things toggleConnect's disconnect branch updates.
    func handlePairingCallback(_ url: URL) {
        shLog("PAIR CALLBACK received: \(url.absoluteString)")
        guard DeviceAuth.completePairing(from: url) else {
            shLog("PAIR CALLBACK rejected (bad scheme/host or missing token)")
            return
        }
        connectMenuItem.title = "Disconnect account"
        resolveBackend()
        // Reuse the same corner-popup system as every other moment, rather
        // than pulling in UserNotifications (its own separate permission
        // prompt) just for a one-line confirmation.
        Popup.shared.show(title: "Connected", message: "This Mac's activity now reaches your dashboard.", crisis: false)
    }
    @objc private func snooze1h() { Snooze.set(hours: 1) }
    @objc private func snooze2h() { Snooze.set(hours: 2) }
    @objc private func resumeNow() { Snooze.clear() }
    @objc private func checkPerm() {
        if requestAccessibility() && !monitoringStarted {
            monitoringStarted = true
            setStatus()
            monitor.start(); behavioral.start()
        }
        // Screen Recording missing? Take the user straight to the toggle.
        if !CGPreflightScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
