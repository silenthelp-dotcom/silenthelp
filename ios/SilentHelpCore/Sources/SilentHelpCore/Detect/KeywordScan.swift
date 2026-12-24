import Foundation

/// One keyword hit (`{"phrase", "category", "tier"}` in layer1; tier "1"/"3" as Int).
public struct Hit: Codable, Equatable, Sendable {
    public let phrase: String
    public let category: String
    public let tier: Int

    public init(phrase: String, category: String, tier: Int) {
        self.phrase = phrase
        self.category = category
        self.tier = tier
    }
}

/// Result of `layer1._scan_core` on one normalized spelling.
public struct RawScan: Equatable, Sendable {
    public let level: Int
    public let tier3: Bool
    public let hits: [Hit]
    public let categories: [String]
    /// `joking_context`: a laugh marker is present and nothing is always-serious.
    public let joking: Bool
    /// `received_threat`: a threat aimed at the user, with no laugh marker near it.
    public let receivedThreat: Bool
    /// `always_serious`: some surviving hit phrase is an explicit self-harm term.
    public let alwaysSerious: Bool

    public var matched: Bool { !hits.isEmpty }

    public init(level: Int, tier3: Bool, hits: [Hit], categories: [String],
                joking: Bool = false, receivedThreat: Bool = false, alwaysSerious: Bool = false) {
        self.level = level
        self.tier3 = tier3
        self.hits = hits
        self.categories = categories
        self.joking = joking
        self.receivedThreat = receivedThreat
        self.alwaysSerious = alwaysSerious
    }
}

/// Port of layer1's keyword matchers: `_scan_core`, `_fuzzy_scan`,
/// `_benign_spans` / `_benign_swallows`, `_is_ambiguous`, and the per-level
/// rule / template / exact / root / pair regexes. All span arithmetic is in
/// code points, as in Python.
public enum KeywordScan {
    typealias Span = (start: Int, end: Int)

    /// Port of `layer1._scan_core`: the keyword matchers over ONE spelling.
    ///
    /// - Precondition: `text` must be `TextPrep.normalize` output (or a
    ///   `deobfuscate` / `defill` of it), exactly as Python's `scan()` feeds
    ///   `_scan_core`. Raw input is not lowercased, NFKC'd or space-collapsed
    ///   here, and the matchers assume all three.
    public static func scanCore(_ text: String) -> RawScan {
        let d = ScanData.shared
        let t = PyText(text)

        let benign = t.spans(d.benign)
        // An explicit "not joking / for real" marker anywhere wins over every
        // laugh marker: no hyperbole drop, no fuzzy skip, not joking.
        let seriousMarker = Py.matches(d.seriousMarker, text)
        let laughSpans = seriousMarker ? [] : t.spans(d.laugh)
        let alwaysSeriousText = Py.matches(d.alwaysSerious, text)

        let threatM = d.receivedThreat.firstMatch(in: text, range: t.full)
        var receivedThreat = false
        if let tm = threatM {
            let sp = t.span(tm.range)
            let near = laughSpans.contains { $0.start <= sp.end + d.jokeRadius && $0.end >= sp.start - d.jokeRadius }
            receivedThreat = !near
        }

        func nearLaugh(_ sp: Span) -> Bool {
            laughSpans.contains { $0.start <= sp.end + d.jokeRadius && $0.end >= sp.start - d.jokeRadius }
        }

        let mundane = Py.matches(d.mundane, text)

        func keep(_ m: NSTextCheckingResult) -> Bool {
            let sp = t.span(m.range)
            let phrase = Py.lower(t.ns.substring(with: m.range))
            if benignSwallows(sp, phrase, benign, d) { return false }
            if !alwaysSeriousText && d.hyperbole.contains(phrase) && nearLaugh(sp) { return false }
            if !alwaysSeriousText && isAmbiguous(phrase, d) {
                if mundane || nearLaugh(sp) { return false }
                let end16 = m.range.location + m.range.length
                if d.innocentCompletion.firstMatch(
                    in: text, options: [.anchored, .withTransparentBounds],
                    range: NSRange(location: end16, length: t.ns.length - end16)) != nil {
                    return false
                }
            }
            return true
        }

        let joking = !laughSpans.isEmpty

        var hits: [Hit] = []
        var categories: [String] = []
        var tier3 = false

        for lvl in d.levels {
            let tier = lvl.bypassesGate ? 3 : 1
            let negSpans = lvl.neg.flatMap { t.spans($0) }

            func keepLvl(_ m: NSTextCheckingResult) -> Bool {
                let sp = t.span(m.range)
                if negSpans.contains(where: { $0.start < sp.end && sp.start < $0.end }) { return false }
                return keep(m)
            }

            var found = Set<String>()
            for rx in lvl.matchers {
                for m in rx.matches(in: text, range: t.full) where keepLvl(m) {
                    found.insert(t.ns.substring(with: m.range))
                }
            }
            if !found.isEmpty {
                categories.append(lvl.category)
                if lvl.bypassesGate { tier3 = true }
                for phrase in Py.sorted(found) {
                    hits.append(Hit(phrase: phrase, category: lvl.category, tier: tier))
                }
            }
        }

        var fuzzyLevel = 0
        if !(joking && !alwaysSeriousText) {
            for (word, lvlNum) in fuzzyScan(text, benign: benign) {
                fuzzyLevel = max(fuzzyLevel, lvlNum)
                hits.append(Hit(phrase: word, category: "fuzzy", tier: 1))
            }
        }

        if receivedThreat, let tm = threatM {
            hits.append(Hit(phrase: Py.strip(Py.lower(t.ns.substring(with: tm.range))),
                            category: "received_threat", tier: 3))
            if !categories.contains("received_threat") { categories.append("received_threat") }
        }

        let catLevel = categories.map { d.categoryLevel[$0] ?? 0 }.max() ?? 0
        let level = tier3 ? 4 : max(catLevel, fuzzyLevel, receivedThreat ? 3 : 0)

        return RawScan(
            level: level, tier3: tier3, hits: hits, categories: categories,
            joking: joking && !alwaysSeriousText,
            receivedThreat: receivedThreat,
            alwaysSerious: hits.contains { Py.matches(d.alwaysSerious, $0.phrase) }
        )
    }

    // MARK: context guard

    /// `_benign_spans`
    static func benignSpans(_ text: String) -> [Span] {
        PyText(text).spans(ScanData.shared.benign)
    }

    /// `_in_benign`
    static func inBenign(_ sp: Span, _ benign: [Span]) -> Bool {
        benign.contains { $0.start <= sp.start && sp.end <= $0.end }
    }

    /// `_benign_swallows`
    static func benignSwallows(_ sp: Span, _ phrase: String, _ benign: [Span], _ d: ScanData) -> Bool {
        for b in benign where b.start <= sp.start && sp.end <= b.end {
            if b.end == sp.end && d.dbPhrases.contains(phrase) { continue }
            return true
        }
        return false
    }

    /// `_is_ambiguous` (Python `in` on str = substring test).
    static func isAmbiguous(_ phrase: String, _ d: ScanData = .shared) -> Bool {
        if d.ambiguousRoots.contains(phrase) { return true }
        return d.ambiguousRoots.contains { contains($0, phrase) || contains(phrase, $0) }
    }

    /// Python `needle in hay` for str (code-point substring; "" is in everything).
    static func contains(_ hay: String, _ needle: String) -> Bool {
        needle.isEmpty || hay.utf8.count >= needle.utf8.count && hay.range(of: needle, options: .literal) != nil
    }

    // MARK: fuzzy

    /// `_collapse_repeats`: `re.sub(r"(.)\1{1,}", r"\1", w)`.
    static func collapseRepeats(_ w: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        var i = 0
        while i < w.count {
            let c = w[i]
            out.append(c)
            var j = i + 1
            if c != "\n" { while j < w.count && w[j] == c { j += 1 } }
            i = j
        }
        return out
    }

    /// `_lev1`
    static func lev1(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Bool {
        if a == b { return true }
        let la = a.count, lb = b.count
        if abs(la - lb) > 1 { return false }
        var i = 0
        while i < min(la, lb) && a[i] == b[i] { i += 1 }
        func tail(_ x: [Unicode.Scalar], _ k: Int) -> ArraySlice<Unicode.Scalar> { x[min(k, x.count)...] }
        if la == lb {
            if tail(a, i + 1) == tail(b, i + 1) { return true }
            return i + 1 < la && a[i] == b[i + 1] && a[i + 1] == b[i] && tail(a, i + 2) == tail(b, i + 2)
        }
        if la < lb { return tail(a, i) == tail(b, i + 1) }
        return tail(a, i + 1) == tail(b, i)
    }

    /// `_is_real_word`
    static func isRealWord(_ tok: String, _ d: ScanData) -> Bool {
        if d.fuzzyWordSet.contains(tok) { return false }
        return d.fuzzyStopwords.contains(tok) || d.systemWords.contains(tok)
    }

    /// `_fuzzy_scan`: `[(canonical_word, level)]` in dict insertion order.
    static func fuzzyScan(_ text: String, benign: [Span] = []) -> [(String, Int)] {
        let d = ScanData.shared
        var found: [(String, Int)] = []
        func put(_ w: String, _ l: Int) {
            if let i = found.firstIndex(where: { $0.0 == w }) { found[i].1 = l } else { found.append((w, l)) }
        }
        let low = Py.lower(text)
        let lt = PyText(low)
        let words = d.wordRe.matches(in: low, range: lt.full)
        let toks = words.map { lt.ns.substring(with: $0.range) }
        let bareFeeling = !toks.isEmpty && toks.count <= 3 && !toks.contains { d.otherSubjects.contains($0) }
        let orig = PyText(text)
        for (m, tok) in zip(words, toks) {
            let sp = lt.span(m.range)
            if Py.len(tok) < 3 || isRealWord(tok, d) { continue }
            if !bareFeeling {
                // _SELF_ATTRIB_RE.search(text, max(0, start - window), start):
                // endpos truncates the string; pos keeps lookbehind context.
                let endpos = min(sp.start, orig.count)
                let pos = min(max(0, sp.start - d.attribWindow), endpos)
                let head = Py.string(orig.scalars[0..<endpos])
                let hns = head as NSString
                let pos16 = orig.u16(pos)
                let hit = d.selfAttrib.firstMatch(
                    in: head, options: [.withTransparentBounds],
                    range: NSRange(location: pos16, length: hns.length - pos16))
                if hit == nil { continue }
            }
            if inBenign(sp, benign) { continue }
            let ts = Py.scalars(tok)
            let c = collapseRepeats(ts)
            for f in d.fuzzyWords {
                let match: Bool
                if f.scalars.count < 4 {
                    match = c == f.collapsed
                } else {
                    match = lev1(c, f.collapsed) || lev1(ts, f.scalars)
                }
                if match {
                    put(f.word, f.level)
                    break
                }
            }
        }
        return found
    }
}

/// A string with code-point <-> UTF-16 offset maps for NSRegularExpression.
struct PyText {
    let ns: NSString
    let scalars: [Unicode.Scalar]
    /// UTF-16 offset of each code point index (count + 1 entries).
    private let toU16: [Int]
    /// Code-point index of each UTF-16 offset (length + 1 entries).
    private let toCP: [Int]

    init(_ s: String) {
        ns = s as NSString
        scalars = Array(s.unicodeScalars)
        var a = [Int](), b = [Int]()
        a.reserveCapacity(scalars.count + 1)
        b.reserveCapacity(ns.length + 1)
        var u = 0
        for (i, c) in scalars.enumerated() {
            a.append(u)
            let w = c.value > 0xFFFF ? 2 : 1
            for _ in 0..<w { b.append(i) }
            u += w
        }
        a.append(u)
        b.append(scalars.count)
        toU16 = a
        toCP = b
    }

    var count: Int { scalars.count }
    var full: NSRange { NSRange(location: 0, length: ns.length) }
    func u16(_ cp: Int) -> Int { toU16[cp] }
    func span(_ r: NSRange) -> KeywordScan.Span { (toCP[r.location], toCP[r.location + r.length]) }
    func spans(_ rx: NSRegularExpression) -> [KeywordScan.Span] {
        rx.matches(in: ns as String, range: full).map { span($0.range) }
    }
}

extension Py {
    /// `str.strip()`
    static func strip(_ s: String) -> String {
        let a = scalars(s)
        var i = 0, j = a.count
        while i < j && isSpace(a[i]) { i += 1 }
        while j > i && isSpace(a[j - 1]) { j -= 1 }
        return string(a[i..<j])
    }
}

/// Tables and regexes `_scan_core` reads, all from `Layer1Bundle`.
final class ScanData: @unchecked Sendable {
    static let shared = ScanData(Layer1Bundle.shared)

    struct Level {
        let category: String
        let bypassesGate: Bool
        /// rules, templates, exact, roots, pair — in `_scan_core` order.
        let matchers: [NSRegularExpression]
        let neg: [NSRegularExpression]
    }

    struct FuzzyWord {
        let word: String
        let level: Int
        let scalars: [Unicode.Scalar]
        let collapsed: [Unicode.Scalar]
    }

    let levels: [Level]
    let benign, laugh, seriousMarker, receivedThreat, alwaysSerious, selfAttrib, mundane, innocentCompletion, wordRe: NSRegularExpression
    let jokeRadius: Int
    let attribWindow: Int
    let hyperbole: Set<String>
    let ambiguousRoots: [String]
    let dbPhrases: Set<String>
    let fuzzyWords: [FuzzyWord]
    let fuzzyWordSet: Set<String>
    let fuzzyStopwords: Set<String>
    let systemWords: SortedWordList
    let otherSubjects: Set<String>
    let categoryLevel: [String: Int]

    init(_ b: Layer1Bundle) {
        levels = b.db.map { lvl in
            let c = lvl.compiled
            func rx(_ src: String) -> NSRegularExpression { Layer1Bundle.compile(src, name: lvl.file) }
            var m: [NSRegularExpression] = []
            m += c.rules.map { rx($0[1].string!) }
            m += c.templates.map { rx($0[1].string!) }
            for s in [c.exactRe, c.rootsRe, c.pairRe] { if let s { m.append(rx(s)) } }
            var bypass = false
            switch lvl.doc.object?["bypasses_four_day_trend_gate"] {
            case .bool(let v)?: bypass = v
            case nil, .null?: bypass = false  // Python bool(doc.get(...)) of a missing key
            default: fatalError("\(lvl.file): bypasses_four_day_trend_gate is not a bool")
            }
            let neg = c.neg.map { src -> NSRegularExpression in
                guard let src else { fatalError("\(lvl.file): null negative_context_regex in bundle") }
                return rx(src)
            }
            return Level(category: lvl.category, bypassesGate: bypass, matchers: m, neg: neg)
        }
        benign = b.pattern("_BENIGN_RE")
        laugh = b.pattern("_LAUGH_RE")
        seriousMarker = b.pattern("_SERIOUS_MARKER")
        receivedThreat = b.pattern("_RECEIVED_THREAT_RE")
        alwaysSerious = b.pattern("_ALWAYS_SERIOUS_RE")
        selfAttrib = b.pattern("_SELF_ATTRIB_RE")
        mundane = b.pattern("_MUNDANE_OBJECT_RE")
        innocentCompletion = b.pattern("_INNOCENT_COMPLETION_RE")
        wordRe = b.pattern("_WORD_RE")
        jokeRadius = b.int("_JOKE_RADIUS")
        attribWindow = b.int("_ATTRIB_WINDOW")
        hyperbole = b.stringSet("_HYPERBOLE")
        ambiguousRoots = b.stringList("_AMBIGUOUS_ROOTS")
        dbPhrases = Set(b.dbPhrases)
        fuzzyWords = b.orderedIntPairs("_FUZZY_WORDS").map { w, l in
            let s = Py.scalars(w)
            return FuzzyWord(word: w, level: l, scalars: s, collapsed: KeywordScan.collapseRepeats(s))
        }
        fuzzyWordSet = Set(fuzzyWords.map(\.word))
        fuzzyStopwords = b.stringSet("_FUZZY_STOPWORDS")
        systemWords = b.systemWords
        otherSubjects = b.stringSet("_OTHER_SUBJECTS")
        categoryLevel = b.intMap("CATEGORY_LEVEL")
    }
}
