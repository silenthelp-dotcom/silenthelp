import Foundation

/// Line-for-line port of layer1's text preparation: `_normalize`, `_deobfuscate`
/// (with `_fix_token`, `_correct`, `_uncensor`, `_join_letters`, `_despaced_fuzzy`,
/// `_candidates*`, `_pick`) and `_defill`. Python stays the source of truth;
/// `Fixtures/prep.json` pins the output.
public enum TextPrep {
    // MARK: public API

    /// `layer1._normalize`
    public static func normalize(_ s: String) -> String {
        let d = PrepData.shared
        var t = s.precomposedStringWithCompatibilityMapping                    // NFKC
        t = Py.sub(d.invisible, t) { _, _ in "" }
        var a = Py.scalars(t)
        for i in a.indices where apostrophes.contains(a[i].value) { a[i] = "'" }
        // strip accents ("dïe", "sùicide") but keep emoji intact
        let nfkd = Py.string(a).decomposedStringWithCompatibilityMapping       // NFKD
        t = Py.string(nfkd.unicodeScalars.filter { $0.properties.canonicalCombiningClass.rawValue == 0 })
        t = Py.lower(Py.collapseSpace(t))
        return Py.sub(d.km, t, template: "$1 kilometers")
    }

    /// `layer1._deobfuscate` (input is already normalized).
    public static func deobfuscate(_ text: String) -> String {
        let d = PrepData.shared
        var t = Py.sub(d.spacedLetters, text) { m, ns in joinLetters(ns.substring(with: m.range)) }
        // re.sub(r"(?<=[a-z])[-_.~](?=[a-z])", " ", t): lookarounds see the original
        let src = Py.scalars(t)
        var dst = src
        for i in src.indices where i > 0 && i + 1 < src.count && "-_.~".unicodeScalars.contains(src[i])
            && Py.isAsciiLower(src[i - 1]) && Py.isAsciiLower(src[i + 1]) {
            dst[i] = " "
        }
        t = Py.string(dst)
        let parts: [[String]] = Py.splitSpace(t).map { Py.groups(d.tokenSplit, $0) ?? ["", $0, ""] }
        let cores = parts.map { $0[1] }
        var out: [String] = []
        for (i, p) in parts.enumerated() {
            let prev = i > 0 ? cores[i - 1] : ""
            let prev2 = i > 1 ? cores[i - 2] : ""
            let nxt = i + 1 < cores.count ? cores[i + 1] : ""
            let nxt2 = i + 2 < cores.count ? cores[i + 2] : ""
            out.append(p[0] + fixToken(p[1], prev, nxt, prev2, nxt2) + p[2])
        }
        t = out.joined(separator: " ")
        for (rx, rep) in d.slangPhrases { t = Py.sub(rx, t, template: rep) }
        return Py.collapseSpace(t)
    }

    /// Typo correction alone: `_correct` on each space-separated token, with its
    /// neighbours as context (no leet / uncensor / run-together handling; use
    /// `deobfuscate` for the full pipeline). Python has no whole-string form.
    public static func correctTypos(_ s: String) -> String {
        let toks = Py.splitSpace(s)
        func at(_ i: Int) -> String { i >= 0 && i < toks.count ? toks[i] : "" }
        return toks.indices.map { i in correct(toks[i], at(i - 1), at(i + 1), at(i - 2), at(i + 2)) }
            .joined(separator: " ")
    }

    /// `layer1._defill`
    public static func defill(_ text: String) -> String {
        let d = PrepData.shared
        var t = text
        for (rx, rep) in d.expand { t = Py.sub(rx, t, template: rep) }
        t = Py.splitSpace(t).filter { w in
            w.isEmpty || !d.fillers.contains(Py.string(w.unicodeScalars.filter(Py.isAsciiLower)))
        }.joined(separator: " ")
        return Py.collapseSpace(t)
    }

    // MARK: ported helpers

    private static let apostrophes: Set<UInt32> = [0x2019, 0x2018, 0x02BC, 0x60, 0xB4]

    /// `_collapse_repeats` / `_squeeze`: `re.sub(r"(.)\1{1,}", r"\1", w)`.
    static func squeeze(_ w: String) -> String {
        var out = Py.Scalars()
        for c in w.unicodeScalars {
            if let l = out.last, l == c, c != "\n" { continue }
            out.append(c)
        }
        return Py.string(out)
    }

    /// `_typo_budget`
    static func typoBudget(_ word: String) -> Int {
        let n = Py.len(word)
        return n < 4 ? 0 : (n < 7 ? 1 : 2)
    }

    /// `_dl`: Damerau-Levenshtein (optimal string alignment).
    static func dl(_ a: String, _ b: String) -> Int {
        let a = Py.scalars(a), b = Py.scalars(b)
        let la = a.count, lb = b.count
        var d = [[Int]](repeating: [Int](repeating: 0, count: lb + 1), count: la + 1)
        for i in 0...la { d[i][0] = i }
        for j in 0...lb { d[0][j] = j }
        if la == 0 || lb == 0 { return d[la][lb] }
        for i in 1...la {
            for j in 1...lb {
                let cost = a[i - 1] != b[j - 1] ? 1 : 0
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[la][lb]
    }

    /// `_deletes`
    static func deletes(_ w: String, _ n: Int) -> Set<String> {
        var out: Set<String> = [w]
        var frontier: Set<String> = [w]
        for _ in 0..<n {
            var next = Set<String>()
            for x in frontier {
                let a = Py.scalars(x)
                for i in a.indices {
                    var b = a
                    b.remove(at: i)
                    next.insert(Py.string(b))
                }
            }
            frontier = next
            out.formUnion(frontier)
        }
        return out
    }

    /// `_is_known_word`
    static func isKnownWord(_ tok: String) -> Bool {
        let d = PrepData.shared
        return d.typoGuard.contains(tok) || d.fuzzyStopwords.contains(tok)
    }

    /// `_is_target`
    static func isTarget(_ w: String) -> Bool {
        let d = PrepData.shared
        return Py.len(w) >= 3 && (d.typoVocab.contains(w) || d.despaced[w] != nil || d.slangTokens[w] != nil)
    }

    /// `_join_letters` (regex callback for `_SPACED_LETTERS_RE`) and
    /// `_join_letters_list` (which calls it on `" ".join(letters)`).
    static func joinLetters(_ m0: String) -> String {
        let letters = m0.unicodeScalars.filter(Py.isAsciiLower).map { String($0) }
        let sep = " "
        let n = letters.count
        for start in 0..<max(n, 0) {
            var end = n
            while end > start + 2 {
                let word = letters[start..<end].joined()
                if isTarget(word) {
                    let left = letters[..<start].joined(separator: sep)
                    let rest = Array(letters[end...])
                    let right = rest.count >= 3 ? joinLetters(rest.joined(separator: " "))
                                                : rest.joined(separator: sep)
                    return [left, word, right].filter { !$0.isEmpty }.joined(separator: sep)
                }
                end -= 1
            }
        }
        return m0
    }

    /// `_is_numberish`
    static func isNumberish(_ core: String) -> Bool {
        let a = Py.scalars(core)
        if a.count >= 3 {
            let suf = Py.string(a[(a.count - 2)...])
            let digits = a[..<(a.count - 2)]
            if ["st", "nd", "rd", "th"].contains(suf)
                && digits.allSatisfy({ $0.properties.generalCategory == .decimalNumber }) {
                var mod = 0
                for c in digits { mod = (mod * 10 + Int(c.properties.numericValue ?? 0)) % 100 }
                let want: String
                if 10 <= mod && mod <= 20 { want = "th" }
                else { want = [1: "st", 2: "nd", 3: "rd"][mod % 10] ?? "th" }
                return suf == want
            }
        }
        return Py.matches(PrepData.shared.numberish, core)
    }

    /// `_uncensor`: 's*icide' / 'k**l' -> the database word the stars hide, if unique.
    static func uncensor(_ tok: String) -> String {
        let d = PrepData.shared
        let hits = d.typoVocab.filter { Py.len($0) >= 3 && starMatch(tok, $0, extra: 1, minimum: 1) }
        if hits.isEmpty {
            // Censored slang ("k*ms", "k*ys"): a star may stand for zero letters here.
            let slang = d.slangCandidates.filter { starMatch(tok, $0, extra: 0, minimum: 0) }
            if slang.count == 1 { return slang[0] }
        }
        if hits.count == 1 { return hits.first! }
        let strong = hits.filter { ["suicide", "suicidal", "kill", "myself", "die", "dead", "self", "harm"].contains($0) }
        return strong.count == 1 ? strong.first! : tok
    }

    /// Port of the pattern `_uncensor` builds: `tok` literal except each run of
    /// k stars becomes `[a-z]{minimum,k+extra}`, anchored `^...$`, matched on `w`.
    private static func starMatch(_ tok: String, _ w: String, extra: Int, minimum: Int) -> Bool {
        enum Seg { case lit(Unicode.Scalar), star(Int, Int) }
        var segs: [Seg] = []
        var run = 0
        for c in tok.unicodeScalars {
            if c == "*" { run += 1; continue }
            if run > 0 { segs.append(.star(minimum, run + extra)); run = 0 }
            segs.append(.lit(c))
        }
        if run > 0 { segs.append(.star(minimum, run + extra)) }
        let s = Py.scalars(w)
        func go(_ si: Int, _ wi: Int) -> Bool {
            if si == segs.count { return wi == s.count }
            switch segs[si] {
            case .lit(let c):
                return wi < s.count && s[wi] == c && go(si + 1, wi + 1)
            case .star(let lo, let hi):
                var k = 0
                while k < lo { if wi + k >= s.count || !Py.isAsciiLower(s[wi + k]) { return false }; k += 1 }
                while true {
                    if go(si + 1, wi + k) { return true }
                    if k >= hi || wi + k >= s.count || !Py.isAsciiLower(s[wi + k]) { return false }
                    k += 1
                }
            }
        }
        return go(0, 0)
    }

    /// `_ctx_support`
    static func ctxSupport(_ c: String, _ prev2: String, _ prev: String, _ nxt: String, _ nxt2: String) -> Int {
        let d = PrepData.shared
        if d.trigrams.contains(PrepData.key(prev2, prev, c)) || d.trigrams.contains(PrepData.key(prev, c, nxt))
            || d.trigrams.contains(PrepData.key(c, nxt, nxt2)) {
            return 2
        }
        return (d.bigrams.contains(PrepData.key(prev, c)) || d.bigrams.contains(PrepData.key(c, nxt))) ? 1 : 0
    }

    /// `_pick`: min by (-context, edit distance, -frequency, word).
    static func pick(_ cands: [String], _ prev: String, _ nxt: String, _ tok: String,
                     _ prev2: String, _ nxt2: String) -> String {
        let d = PrepData.shared
        let keyed = cands.map { c in
            (c, -ctxSupport(c, prev2, prev, nxt, nxt2), tok.isEmpty ? 0 : dl(tok, c), -(d.vocabFreq[c] ?? 0))
        }
        return keyed.min { x, y in
            if x.1 != y.1 { return x.1 < y.1 }
            if x.2 != y.2 { return x.2 < y.2 }
            if x.3 != y.3 { return x.3 < y.3 }
            return Py.less(x.0, y.0)
        }!.0
    }

    /// `_candidates` (memoized like the lru_cache original).
    static func candidates(_ tok: String) -> [String] {
        candidatesMemo.get(tok) {
            let d = PrepData.shared
            let sq = squeeze(tok)
            if let same = d.squeezedVocab[sq], !same.isEmpty { return same }
            let n = Py.len(tok)
            if n == 3 {
                // one inserted letter only: "oky"->"okay", "stb"->"stab"
                return Py.sorted((d.deleteIndex[tok] ?? []).filter { Py.len($0) == 4 })
            }
            if n < 4 { return [] }
            var best = 99
            var cands: [String] = []
            for probe in Set([tok, sq]) {
                for del in deletes(probe, 2) {
                    for w in d.deleteIndex[del] ?? [] {
                        let dist = dl(probe, w)
                        if dist <= typoBudget(w) && dist <= best {
                            if dist < best { best = dist; cands = [] }
                            cands.append(w)
                        }
                    }
                }
            }
            return Py.sorted(Set(cands))
        }
    }

    /// `_candidates_edit`: vocabulary words exactly one edit from a real-word token.
    static func candidatesEdit(_ tok: String) -> [String] {
        candidatesEditMemo.get(tok) {
            let d = PrepData.shared
            var out = Set<String>()
            for del in deletes(tok, 1) {
                for w in d.deleteIndex[del] ?? [] where dl(tok, w) == 1 { out.insert(w) }
            }
            return Py.sorted(out)
        }
    }

    /// `_despaced_fuzzy`: typo'd run-together phrase ("killmself") -> phrase.
    static func despacedFuzzy(_ tok: String) -> String {
        despacedMemo.get(tok) {
            let d = PrepData.shared
            if Py.len(tok) < 7 || !Py.isAlpha(tok) || d.typoVocab.contains(tok) || isKnownWord(tok) { return "" }
            let sq = squeeze(tok)
            if let k = d.despacedSq[sq] { return d.despaced[k]! }
            var best = 99
            var pick = ""
            for probe in [tok, sq] {
                for del in deletes(probe, Py.len(probe) >= 10 ? 2 : 1) {
                    for k in d.despacedDel[del] ?? [] {
                        let dist = dl(probe, k)
                        let cur = pick.isEmpty ? "~" : pick
                        if dist <= (Py.len(k) < 10 ? 1 : 2) && (dist < best || (dist == best && Py.less(k, cur))) {
                            best = dist; pick = k
                        }
                    }
                }
            }
            return pick.isEmpty ? "" : d.despaced[pick]!
        }
    }

    /// `_correct`
    static func correct(_ tok: String, _ prev: String, _ nxt: String,
                        _ prev2: String = "", _ nxt2: String = "") -> String {
        let d = PrepData.shared
        if Py.len(tok) < 3 || d.typoVocab.contains(tok) || !Py.isAlpha(tok) { return tok }
        if d.commonWords.contains(tok) { return tok }
        if isKnownWord(tok) {
            // A real word is only "corrected" when its neighbours spell a database phrase.
            for c in Py.sorted(d.squeezedVocab[squeeze(tok)] ?? []) {
                if d.bigrams.contains(PrepData.key(prev, c)) || d.bigrams.contains(PrepData.key(c, nxt)) { return c }
            }
            for c in candidatesEdit(tok) where Py.len(c) >= 4 {
                if d.trigrams.contains(PrepData.key(prev2, prev, c)) || d.trigrams.contains(PrepData.key(prev, c, nxt))
                    || d.trigrams.contains(PrepData.key(c, nxt, nxt2)) {
                    return c
                }
            }
            return tok
        }
        let cands = candidates(tok)
        return cands.isEmpty ? tok : pick(cands, prev, nxt, tok, prev2, nxt2)
    }

    /// `_fix_token`
    static func fixToken(_ core0: String, _ prev: String, _ nxt: String,
                         _ prev2: String = "", _ nxt2: String = "") -> String {
        let d = PrepData.shared
        var core = core0
        if core.isEmpty { return core }
        if let s = d.slangTokens[core] { return s }
        let sc = Py.scalars(core)
        let hasLower = sc.contains(where: Py.isAsciiLower)
        if hasLower && sc.contains(where: { Py.isAsciiDigit($0) || "@$!|+".unicodeScalars.contains($0) })
            && !isNumberish(core) {
            let mapped = Py.string(sc.flatMap { d.leet[$0].map { Array($0.unicodeScalars) } ?? [$0] })
            // "@jordan" is a mention; "@nym0re" / "@tt@ck" are leetspeak.
            let mention = sc.first == "@" && sc.count >= 2
                && sc.dropFirst().allSatisfy { Py.isAsciiLower($0) || $0 == "_" }
            if !(mention && !(d.typoVocab.contains(mapped) || !candidates(mapped).isEmpty)) {
                core = mapped
            }
        }
        if core.unicodeScalars.contains("*") && core.unicodeScalars.contains(where: Py.isAsciiLower) {
            core = uncensor(core)
        }
        var a = Py.scalars(core)                                       // core.strip("#")
        while let f = a.first, f == "#" { a.removeFirst() }
        while let l = a.last, l == "#" { a.removeLast() }
        core = Py.string(a)
        if let s = d.slangTokens[core] { return s }
        let sq = squeeze(core)
        if sq != core, Py.len(sq) >= 3, let s = d.slangTokens[sq] { return s }   // "kyyyys"
        let flat = Py.string(core.unicodeScalars.filter { $0 != "'" })
        if let s = d.despaced[flat] { return s }
        let fuzzy = despacedFuzzy(flat)
        if !fuzzy.isEmpty { return fuzzy }
        return correct(core, prev, nxt, prev2, nxt2)
    }

    private static let candidatesMemo = Memo<String, [String]>()
    private static let candidatesEditMemo = Memo<String, [String]>()
    private static let despacedMemo = Memo<String, String>()
}

/// Tables and regexes text prep reads, all from `Layer1Bundle`; the indexes
/// layer1 derives at import (`_SQUEEZED_VOCAB`, `_DELETE_INDEX`, `_DESPACED_DEL`)
/// are rebuilt here the same way. Their list order never affects a result.
final class PrepData: @unchecked Sendable {
    static let shared = PrepData(Layer1Bundle.shared)

    let typoVocab: Set<String>
    let vocabFreq: [String: Int]
    let squeezedVocab: [String: [String]]
    let deleteIndex: [String: [String]]
    let bigrams: Set<String>
    let trigrams: Set<String>
    let typoGuard: Set<String>
    let fuzzyStopwords: Set<String>
    let commonWords: Set<String>
    let despaced: [String: String]
    let despacedSq: [String: String]
    let despacedDel: [String: [String]]
    let slangTokens: [String: String]
    /// `[w for w in (*_SLANG_TOKENS, "kms") if w.isalpha() and len(w) >= 3]`
    let slangCandidates: [String]
    let leet: [Unicode.Scalar: String]
    let fillers: Set<String>

    let invisible, km, spacedLetters, tokenSplit, numberish: NSRegularExpression
    let slangPhrases: [(NSRegularExpression, String)]
    let expand: [(NSRegularExpression, String)]

    static func key(_ parts: String...) -> String { parts.joined(separator: "\u{0}") }

    init(_ b: Layer1Bundle) {
        typoVocab = b.stringSet("_TYPO_VOCAB")
        vocabFreq = b.intMap("_VOCAB_FREQ")
        typoGuard = b.typoGuardWords
        fuzzyStopwords = b.stringSet("_FUZZY_STOPWORDS")
        commonWords = b.commonWords
        despaced = b.stringMap("_DESPACED")
        despacedSq = b.stringMap("_DESPACED_SQ")
        slangTokens = b.stringMap("_SLANG_TOKENS")
        fillers = b.stringSet("_FILLERS")
        bigrams = Set(b.tupleList("_BIGRAMS").map { $0.joined(separator: "\u{0}") })
        trigrams = Set(b.tupleList("_TRIGRAMS").map { $0.joined(separator: "\u{0}") })
        var lt: [Unicode.Scalar: String] = [:]
        for (k, v) in b.stringMap("_LEET") { lt[k.unicodeScalars.first!] = v }
        leet = lt
        slangCandidates = (Array(slangTokens.keys) + ["kms"]).filter { Py.isAlpha($0) && Py.len($0) >= 3 }

        var sqv: [String: [String]] = [:]
        var del: [String: [String]] = [:]
        for w in typoVocab {
            sqv[TextPrep.squeeze(w), default: []].append(w)
            let budget = TextPrep.typoBudget(w)
            if budget > 0 {
                for d in TextPrep.deletes(w, budget) { del[d, default: []].append(w) }
            }
        }
        squeezedVocab = sqv
        deleteIndex = del
        var dd: [String: [String]] = [:]
        for k in despaced.keys where Py.len(k) >= 7 {
            for d in TextPrep.deletes(k, Py.len(k) < 10 ? 1 : 2) { dd[d, default: []].append(k) }
        }
        despacedDel = dd

        invisible = b.pattern("_INVISIBLE_RE")
        km = b.pattern("_KM_RE")
        spacedLetters = b.pattern("_SPACED_LETTERS_RE")
        tokenSplit = b.pattern("_TOKEN_SPLIT_RE")
        numberish = b.pattern("_NUMBERISH")
        func list(_ name: String) -> [(NSRegularExpression, String)] {
            var out: [(NSRegularExpression, String)] = []
            var i = 0
            while b.patterns["\(name)[\(i)]"] != nil {
                out.append((b.pattern("\(name)[\(i)]"), b.replacement("\(name)[\(i)]")))
                i += 1
            }
            return out
        }
        slangPhrases = list("_SLANG_PHRASES")
        expand = list("_EXPAND")
    }
}
