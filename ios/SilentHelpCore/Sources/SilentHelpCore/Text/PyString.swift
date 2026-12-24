import Foundation

/// Python `str` / `re` semantics the port relies on. Python indexes strings by
/// code point, so everything that slices or measures works on Unicode scalars,
/// never on Swift `Character`s (a space followed by U+FE0F is one Character).
enum Py {
    typealias Scalars = [Unicode.Scalar]

    static func scalars(_ s: String) -> Scalars { Array(s.unicodeScalars) }

    static func string<S: Sequence>(_ s: S) -> String where S.Element == Unicode.Scalar {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: s)
        return String(v)
    }

    /// `len(s)`
    static func len(_ s: String) -> Int { s.unicodeScalars.count }

    /// Python `str.isspace()` == regex `\s` on str (verified over all code points, Python 3.14).
    static func isSpace(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A,
             0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    /// `re.sub(r"\s+", " ", s).strip()`
    static func collapseSpace(_ s: String) -> String {
        var out = Scalars()
        var pending = false
        for c in s.unicodeScalars {
            if isSpace(c) {
                pending = true
            } else {
                if pending && !out.isEmpty { out.append(" ") }
                pending = false
                out.append(c)
            }
        }
        return string(out)
    }

    /// `s.split(" ")` (keeps empty pieces).
    static func splitSpace(_ s: String) -> [String] {
        var out: [String] = []
        var cur = Scalars()
        for c in s.unicodeScalars {
            if c == " " { out.append(string(cur)); cur.removeAll() } else { cur.append(c) }
        }
        out.append(string(cur))
        return out
    }

    static func isLetter(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    /// `s.isalpha()`
    static func isAlpha(_ s: String) -> Bool {
        var any = false
        for c in s.unicodeScalars {
            guard isLetter(c) else { return false }
            any = true
        }
        return any
    }

    static func isAsciiLower(_ c: Unicode.Scalar) -> Bool { c.value >= 0x61 && c.value <= 0x7A }
    static func isAsciiDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 0x30 && c.value <= 0x39 }

    /// Python string ordering: lexicographic by code point.
    static func less(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars)
    }

    static func sorted<S: Sequence>(_ s: S) -> [String] where S.Element == String {
        s.sorted(by: less)
    }

    /// Python `str.lower()`: full lowercase mapping plus the Final_Sigma rule
    /// (CPython `handle_capital_sigma`).
    static func lower(_ s: String) -> String {
        let a = scalars(s)
        var out = String.UnicodeScalarView()
        for (i, c) in a.enumerated() {
            if c.value == 0x03A3 {
                out.append(finalSigma(a, i) ? "\u{03C2}" : "\u{03C3}")
            } else {
                out.append(contentsOf: c.properties.lowercaseMapping.unicodeScalars)
            }
        }
        return String(out)
    }

    private static func finalSigma(_ a: Scalars, _ i: Int) -> Bool {
        var j = i - 1
        while j >= 0 && a[j].properties.isCaseIgnorable { j -= 1 }
        guard j >= 0 && a[j].properties.isCased else { return false }
        j = i + 1
        while j < a.count && a[j].properties.isCaseIgnorable { j += 1 }
        return j == a.count || !a[j].properties.isCased
    }

    // MARK: regex (NSRegularExpression works in UTF-16; matches fall on scalar boundaries)

    /// `rx.sub(fn, s)`
    static func sub(_ rx: NSRegularExpression, _ s: String,
                    _ repl: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        let ms = rx.matches(in: s, range: NSRange(location: 0, length: ns.length))
        if ms.isEmpty { return s }
        var out = ""
        var last = 0
        for m in ms {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += repl(m, ns)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// `rx.sub(template, s)` with an exporter template: `$n` = group n (empty when
    /// the group did not take part, as in Python 3.5+), `\x` = literal x.
    static func sub(_ rx: NSRegularExpression, _ s: String, template: String) -> String {
        let t = scalars(template)
        return sub(rx, s) { m, ns in
            var out = ""
            var i = 0
            while i < t.count {
                let c = t[i]
                if c == "\\" && i + 1 < t.count {
                    out.unicodeScalars.append(t[i + 1]); i += 2; continue
                }
                if c == "$" && i + 1 < t.count && isAsciiDigit(t[i + 1]) {
                    let r = m.range(at: Int(t[i + 1].value - 0x30))
                    if r.location != NSNotFound { out += ns.substring(with: r) }
                    i += 2; continue
                }
                out.unicodeScalars.append(c); i += 1
            }
            return out
        }
    }

    /// Groups of a match anchored by the pattern itself (`^...$`); nil groups -> "".
    static func groups(_ rx: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    static func matches(_ rx: NSRegularExpression, _ s: String) -> Bool {
        rx.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }
}

/// Thread-safe memo with a size cap (stands in for `functools.lru_cache`; only
/// speed depends on eviction, never results).
final class Memo<K: Hashable, V>: @unchecked Sendable {
    private var map: [K: V] = [:]
    private let lock = NSLock()
    private let cap: Int

    init(cap: Int = 20000) { self.cap = cap }

    func get(_ k: K, _ make: () -> V) -> V {
        lock.lock()
        if let v = map[k] { lock.unlock(); return v }
        lock.unlock()
        let v = make()
        lock.lock()
        if map.count >= cap { map.removeAll(keepingCapacity: true) }
        map[k] = v
        lock.unlock()
        return v
    }
}
