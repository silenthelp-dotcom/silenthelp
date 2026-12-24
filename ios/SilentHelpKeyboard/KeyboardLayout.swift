// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen and unit tests.
#if SILENTHELP_KEYBOARD || DEBUG
import UIKit

enum ShiftState { case off, on, locked }
enum KeyPage { case letters, numbers, symbols }

/// Which key set the host field asked for (`UIKeyboardType`).
enum KeyboardKind { case text, email, url, numberPad, decimalPad }

/// What the return key shows: the iOS 26 ⏎ icon, the blue send arrow, or a word.
enum ReturnKey: Equatable {
    case `return`
    case send
    case word(String, action: Bool)

    init(_ t: UIReturnKeyType) {
        switch t {
        case .default: self = .return
        case .send: self = .send
        case .go: self = .word("go", action: true)
        case .google, .yahoo, .search: self = .word("search", action: true)
        case .join: self = .word("join", action: true)
        case .next: self = .word("next", action: false)
        case .route: self = .word("route", action: true)
        case .done: self = .word("done", action: false)
        case .emergencyCall: self = .word("call", action: false)
        case .continue: self = .word("continue", action: true)
        @unknown default: self = .return
        }
    }

    var isAction: Bool {
        switch self {
        case .return: return false
        case .send: return true
        case .word(_, let action): return action
        }
    }
}

enum KeyKind: Equatable {
    /// Inserts this text (letters stored lowercase; shift cases them).
    case char(String)
    case shift, delete, space, ret, globe
    /// "123" on letters, "ABC" on 123 / #+=.
    case pageToggle
    /// "#+=" on 123, "123" on #+=.
    case symbolsToggle
    case empty
}

struct KeyCap {
    let kind: KeyKind
    /// Visible key, in the keys area's coordinates.
    let frame: CGRect
    /// Touch target: the key grown to fill the gaps around it (like iOS).
    var hit: CGRect
    let row: Int

    var isModifier: Bool {
        switch kind {
        case .char, .space: return false
        default: return true
        }
    }
}

/// iOS 26/27 portrait key geometry, measured from Apple's keyboard on a
/// 430 pt (iPhone 15 Pro Max) and 440 pt screen and derived from the width.
struct KeyboardMetrics: Equatable {
    var width: CGFloat

    var landscape: Bool { width > 600 }
    /// Suggestion bar / SilentHelp strip row. With `topPad` it puts the
    /// first key row 52 pt below the top of the system's keyboard panel and
    /// the whole view at Apple's height (272 pt on a 440 pt iPhone).
    var barHeight: CGFloat { landscape ? 34 : 44 }
    var keyHeight: CGFloat { landscape ? 33 : (width >= 440 ? 45 : (width >= 400 ? 44 : 43)) }
    var rowGap: CGFloat { landscape ? 6 : (width >= 440 ? 11 : 11.5) }
    /// Screen edge to the first key.
    var side: CGFloat { landscape ? 5 : 6.67 }
    var gap: CGFloat { landscape ? 6 : (width >= 440 ? 6 : 6.67) }
    var topPad: CGFloat { landscape ? 4 : 8 }
    var bottomPad: CGFloat { landscape ? 4 : 7 }
    var pitch: CGFloat { (width - 2 * side + gap) / 10 }
    var keyWidth: CGFloat { pitch - gap }
    var cornerRadius: CGFloat { 7 }
    var keysHeight: CGFloat { topPad + 4 * keyHeight + 3 * rowGap + bottomPad }
    /// Expanded SilentHelp help panel (replaces the bar row while open).
    var expandedHeight: CGFloat { 136 }

    func rowTop(_ r: Int) -> CGFloat { topPad + CGFloat(r) * (keyHeight + rowGap) }
}

enum KeyboardLayout {
    static let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }
    static let numberRows = [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                             ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
                             [".", ",", "?", "!", "'"]]
    static let symbolRows = [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                             ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
                             [".", ",", "?", "!", "'"]]

    static func keys(page: KeyPage, kind: KeyboardKind, globe: Bool, m: KeyboardMetrics) -> [KeyCap] {
        var out: [KeyCap] = []
        if kind == .numberPad || kind == .decimalPad {
            out = numberPad(decimal: kind == .decimalPad, m: m)
            return withHitZones(out, m: m)
        }
        let rows: [[String]]
        switch page {
        case .letters: rows = letterRows
        case .numbers: rows = numberRows
        case .symbols: rows = symbolRows
        }
        let h = m.keyHeight
        func x(_ slot: CGFloat) -> CGFloat { m.side + slot * m.pitch }
        func add(_ k: KeyKind, _ x0: CGFloat, _ x1: CGFloat, _ r: Int) {
            out.append(KeyCap(kind: k, frame: CGRect(x: x0, y: m.rowTop(r), width: x1 - x0, height: h), hit: .zero, row: r))
        }

        // Row 1: ten keys. Row 2: nine (letters, inset half a key) or ten.
        for (i, s) in rows[0].enumerated() { add(.char(s), x(CGFloat(i)), x(CGFloat(i)) + m.keyWidth, 0) }
        let inset: CGFloat = rows[1].count == 9 ? 0.5 : 0
        for (i, s) in rows[1].enumerated() {
            add(.char(s), x(CGFloat(i) + inset), x(CGFloat(i) + inset) + m.keyWidth, 1)
        }

        // Row 3: shift / #+= | keys | delete.
        let zLeft = x(1.5), mRight = x(7.5) + m.keyWidth
        let modRight = zLeft - (m.landscape ? m.gap * 2 : 15.5)
        add(page == .letters ? .shift : .symbolsToggle, m.side, modRight, 2)
        if page == .letters {
            for (i, s) in rows[2].enumerated() { add(.char(s), x(1.5 + CGFloat(i)), x(1.5 + CGFloat(i)) + m.keyWidth, 2) }
        } else {
            let n = CGFloat(rows[2].count)
            let w = (mRight - zLeft - (n - 1) * m.gap) / n
            for (i, s) in rows[2].enumerated() {
                let x0 = zLeft + CGFloat(i) * (w + m.gap)
                add(.char(s), x0, x0 + w, 2)
            }
        }
        add(.delete, m.width - m.side - (modRight - m.side), m.width - m.side, 2)

        // Row 4: 123 [globe] | space (+ email / URL keys) | return.
        let xLeft = x(2.5), mLeft = x(7.5)
        let left0 = m.side, left1 = xLeft - m.gap
        if globe {
            let w = (left1 - left0 - m.gap) / 2
            add(.pageToggle, left0, left0 + w, 3)
            add(.globe, left0 + w + m.gap, left1, 3)
        } else {
            add(.pageToggle, left0, left1, 3)
        }
        let mid0 = xLeft, mid1 = mLeft - m.gap
        switch kind {
        case .email:
            let k = m.keyWidth
            add(.space, mid0, mid1 - 2 * (k + m.gap), 3)
            add(.char("@"), mid1 - 2 * k - m.gap, mid1 - k - m.gap, 3)
            add(.char("."), mid1 - k, mid1, 3)
        case .url:
            let w = (mid1 - mid0 - 2 * m.gap) / 3
            for (i, s) in [".", "/", ".com"].enumerated() {
                let x0 = mid0 + CGFloat(i) * (w + m.gap)
                add(.char(s), x0, x0 + w, 3)
            }
        default:
            add(.space, mid0, mid1, 3)
        }
        add(.ret, mLeft, m.width - m.side, 3)
        return withHitZones(out, m: m)
    }

    private static func numberPad(decimal: Bool, m: KeyboardMetrics) -> [KeyCap] {
        let w = (m.width - 2 * m.side - 2 * m.gap) / 3
        let labels: [[KeyKind]] = [
            [.char("1"), .char("2"), .char("3")],
            [.char("4"), .char("5"), .char("6")],
            [.char("7"), .char("8"), .char("9")],
            [decimal ? .char(".") : .empty, .char("0"), .delete],
        ]
        var out: [KeyCap] = []
        for (r, row) in labels.enumerated() {
            for (c, k) in row.enumerated() {
                let f = CGRect(x: m.side + CGFloat(c) * (w + m.gap), y: m.rowTop(r), width: w, height: m.keyHeight)
                out.append(KeyCap(kind: k, frame: f, hit: .zero, row: r))
            }
        }
        return out
    }

    /// Each key's touch target fills half the gap to its neighbours; edge keys
    /// reach the screen edge, the top row reaches the bar and the bottom row
    /// the bottom of the keyboard.
    static func withHitZones(_ keys: [KeyCap], m: KeyboardMetrics) -> [KeyCap] {
        var out = keys
        for r in 0..<4 {
            let idx = out.indices.filter { out[$0].row == r }.sorted { out[$0].frame.minX < out[$1].frame.minX }
            let top = r == 0 ? 0 : m.rowTop(r) - m.rowGap / 2
            let bottom = r == 3 ? m.keysHeight : m.rowTop(r) + m.keyHeight + m.rowGap / 2
            for (j, i) in idx.enumerated() {
                let f = out[i].frame
                let left = j == 0 ? 0 : (out[idx[j - 1]].frame.maxX + f.minX) / 2
                let right = j == idx.count - 1 ? m.width : (f.maxX + out[idx[j + 1]].frame.minX) / 2
                out[i].hit = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        }
        return out
    }
}

/// iOS 26/27 keyboard colors. Keys are translucent so the system's glass
/// keyboard panel shows through (sampled from Apple's keyboard).
struct KeyPalette {
    let dark: Bool

    var key: UIColor { dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 1, alpha: 0.92) }
    var keyPressed: UIColor { dark ? UIColor(white: 1, alpha: 0.32) : UIColor(white: 0.80, alpha: 0.95) }
    var modifier: UIColor { dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 1, alpha: 0.92) }
    var modifierPressed: UIColor { dark ? UIColor(white: 1, alpha: 0.32) : UIColor(white: 0.80, alpha: 0.95) }
    var text: UIColor { dark ? .white : .black }
    var secondaryText: UIColor { dark ? UIColor(white: 1, alpha: 0.6) : UIColor(white: 0, alpha: 0.5) }
    var separator: UIColor { dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.12) }
    var blue: UIColor { UIColor(red: 0, green: 122 / 255, blue: 1, alpha: 1) }
    var bluePressed: UIColor { UIColor(red: 0, green: 0.38, blue: 0.85, alpha: 1) }
    var blueText: UIColor { dark ? UIColor(red: 0.40, green: 0.69, blue: 1, alpha: 1) : UIColor(red: 0, green: 0.40, blue: 0.88, alpha: 1) }
    /// Key preview bubble (opaque).
    var popup: UIColor { dark ? UIColor(white: 0.39, alpha: 1) : .white }
    var popupShadow: UIColor { dark ? UIColor(white: 0, alpha: 0.5) : UIColor(white: 0, alpha: 0.25) }
    /// Only for the in-app DEBUG preview, which has no system keyboard panel behind it.
    var previewPanel: UIColor { dark ? UIColor(white: 0.125, alpha: 1) : UIColor(red: 0.87, green: 0.87, blue: 0.89, alpha: 1) }
}
#endif
