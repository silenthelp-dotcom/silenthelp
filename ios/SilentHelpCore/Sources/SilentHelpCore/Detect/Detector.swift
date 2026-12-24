import Foundation

/// Result of one `Detector.scan`: layer1.scan's level / tier3 / matched /
/// categories / hits, plus two context flags.
public struct ScanResult: Codable, Equatable, Sendable {
    /// 0 none, 1 low, 2 moderate, 3 high, 4 crisis.
    public let level: Int
    /// `level == 4`.
    public let tier3: Bool
    /// Any hit (keyword or the synthetic "context" hit).
    public let matched: Bool
    public let categories: [String]
    public let hits: [Hit]
    /// The joke / hyperbole cap lowered the keyword level.
    public let isJoke: Bool
    /// Rule-3 context signal OR serious (>= 3) keyword evidence not capped as a
    /// joke: `blocked || (keywordLevel >= 3 && !isJoke)`.
    ///
    /// - `blocked` (context_signals rule 3, regex signals only): a
    ///   context_signals risk signal at >= moderate (plan, means, timeline,
    ///   location, goodbye, passive ideation, explicit, self-harm behaviour,
    ///   abuse, threat-with-secrecy, hopelessness, combined, or the same in the
    ///   split-message join), a "not joking" marker, or risk earlier in the
    ///   conversation (earlier ideation / any earlier distress).
    /// - `keywordLevel` is layer1's keyword-database level for this message
    ///   before any context floor / cap, so keyword-only evidence ("i cut myself
    ///   last night", "i want to die", "i feel worthless") counts too, unless the
    ///   joke cap lowered it ("kms this test 💀" stays false).
    ///
    /// Not covered: keyword hits below 3 (low/moderate) with no context signal,
    /// and context-raised levels that came only from weak signals (level-1
    /// `weak`, `goodbye_soft`, `method_mention`).
    public let realRiskSignal: Bool
    /// context_signals risk-signal names for THIS message (`sorted(sig.risk)`:
    /// e.g. "ideation", "plan", "means", "goodbye", "goodbye_soft"), whether or
    /// not they raised the level. Not part of Python's scan() output; empty in
    /// results decoded from before this field existed.
    public let riskSignals: [String]
    /// context_signals' "not joking" marker on THIS message ("fr fr", "this
    /// isn't a joke", "i mean it", ...). False in results decoded from before
    /// this field existed.
    public let seriousMarker: Bool

    public init(level: Int, tier3: Bool, matched: Bool, categories: [String], hits: [Hit],
                isJoke: Bool, realRiskSignal: Bool, riskSignals: [String] = [], seriousMarker: Bool = false) {
        self.level = level
        self.tier3 = tier3
        self.matched = matched
        self.categories = categories
        self.hits = hits
        self.isJoke = isJoke
        self.realRiskSignal = realRiskSignal
        self.riskSignals = riskSignals
        self.seriousMarker = seriousMarker
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decode(Int.self, forKey: .level)
        tier3 = try c.decode(Bool.self, forKey: .tier3)
        matched = try c.decode(Bool.self, forKey: .matched)
        categories = try c.decode([String].self, forKey: .categories)
        hits = try c.decode([Hit].self, forKey: .hits)
        isJoke = try c.decode(Bool.self, forKey: .isJoke)
        realRiskSignal = try c.decode(Bool.self, forKey: .realRiskSignal)
        riskSignals = try c.decodeIfPresent([String].self, forKey: .riskSignals) ?? []
        seriousMarker = try c.decodeIfPresent(Bool.self, forKey: .seriousMarker) ?? false
    }
}

/// Port of `layer1.scan` (with `_variants`, `_scan_variants`, `_analyze`,
/// `_apply`) over `KeywordScan` and `ContextSignals`. Pure, local, offline.
public enum Detector {
    /// Scan one message.
    ///
    /// - Parameter history: earlier messages from the SAME sender, oldest first
    ///   (Python's `history=`). Empty means no conversation context; only the
    ///   last `_MAX_HISTORY` (6) are used.
    ///   Integration note: Python's live /api/chat path (`request_history`)
    ///   passes at most the last 8 user messages, each truncated to 500
    ///   characters, before scan() keeps the last 6. Callers should apply the
    ///   same truncation to match server behaviour; this function does not.
    public static func scan(_ text: String, history: [String] = []) -> ScanResult {
        let norm = TextPrep.normalize(text)
        if norm.isEmpty {
            return ScanResult(level: 0, tier3: false, matched: false, categories: [], hits: [],
                              isJoke: false, realRiskSignal: false)
        }
        let (base, variants) = scanVariants(norm)
        let sig = analyze(variants)

        var hist: [ContextSignals.HistoryEntry] = []
        var histNorms: [String] = []
        for h in history.suffix(CSData.shared.maxHistory) {
            let hn = TextPrep.normalize(h)
            if hn.isEmpty { continue }
            let (hb, hv) = scanVariants(hn)
            let hs = analyze(hv)
            let hc = ContextSignals.assess(hs, contextBase(hb), text: hv.last!)
            hist.append(.init(level: apply(hb, hc), rawLevel: hb.level, sig: hs,
                              jokeCapped: hc.cap.map { $0 < hb.level } ?? false))
            histNorms.append(hn)
        }

        var joined: ContextSignals.Sig?
        if !histNorms.isEmpty {
            joined = analyze(self.variants((histNorms.suffix(2) + [norm]).joined(separator: " ")))
        }

        let ctx = ContextSignals.assess(sig, contextBase(base), hist, joined: joined, text: variants.last!)
        let level = apply(base, ctx)
        let isJoke = level < base.level  // only the cap can lower
        var hits = base.hits
        var categories = base.categories
        if level > base.level {
            let phrase = (ctx.riskSignals + ctx.historySignals).joined(separator: "+")
            hits.append(Hit(phrase: phrase.isEmpty ? "context" : phrase, category: "context",
                            tier: level == 4 ? 3 : 1))
            if !categories.contains("context") { categories.append("context") }
        }
        return ScanResult(level: level, tier3: level == 4, matched: !hits.isEmpty,
                          categories: categories, hits: hits,
                          isJoke: isJoke, realRiskSignal: ctx.blocked || (base.level >= 3 && !isJoke),
                          riskSignals: ctx.riskSignals, seriousMarker: sig.seriousMarker)
    }

    // MARK: layer1 pipeline helpers

    /// `layer1._variants`: the normalized text, its de-obfuscation and the
    /// de-filled de-obfuscation, deduplicated, empties dropped.
    static func variants(_ norm: String) -> [String] {
        var out = [norm]
        let d = TextPrep.deobfuscate(norm)
        for v in [d, TextPrep.defill(d)] where !v.isEmpty && !out.contains(v) {
            out.append(v)
        }
        return out
    }

    /// `layer1._scan_variants`: best keyword result across the spellings.
    static func scanVariants(_ norm: String) -> (RawScan, [String]) {
        let vs = variants(norm)
        let results = vs.map(KeywordScan.scanCore)
        var best = results[0]
        for r in results.dropFirst() where r.level > best.level { best = r }  // Python max(): first max wins
        if results.count > 1 {
            var seen = Set<[String]>()
            var hits: [Hit] = []
            var cats: [String] = []
            for r in results {
                for h in r.hits where seen.insert([h.phrase, h.category]).inserted {
                    hits.append(h)
                }
                for c in r.categories where !cats.contains(c) { cats.append(c) }
            }
            let threat = results.contains(where: \.receivedThreat)
            best = RawScan(level: threat && best.level < 3 ? 3 : best.level, tier3: best.tier3,
                           hits: hits, categories: cats, joking: results[0].joking,
                           receivedThreat: threat, alwaysSerious: results.contains(where: \.alwaysSerious))
        }
        return (best, vs)
    }

    /// `layer1._analyze`: context signals unioned over the original and the
    /// cleaned-up spelling, with the media-joke remainder rule.
    static func analyze(_ variants: [String]) -> ContextSignals.Sig {
        let first = variants[0], last = variants[variants.count - 1]
        let s0 = ContextSignals.analyze(first), s1 = ContextSignals.analyze(last)
        var out = s0  // words / plan_words / hyperbole_strong stay from the original spelling
        for (k, v) in s1.risk { out.risk[k] = max(out.risk[k] ?? 0, v) }
        out.laugh = s0.laugh || s1.laugh
        out.weakJoke = s0.weakJoke || s1.weakJoke
        out.referent = s0.referent || s1.referent
        out.gaming = s0.gaming || s1.gaming
        out.hyperboleFrame = s0.hyperboleFrame || s1.hyperboleFrame
        out.seriousMarker = s0.seriousMarker || s1.seriousMarker
        out.minimise = s0.minimise || s1.minimise
        out.continuationTime = s0.continuationTime || s1.continuationTime
        out.tired = s0.tired || s1.tired
        out.timeline = s0.timeline || s1.timeline
        out.fiction = s0.fiction || s1.fiction
        out.mediaActivity = s0.mediaActivity || s1.mediaActivity
        if out.mediaActivity {
            // Remainder rule: the media joke only counts if, with that phrase cut
            // out, nothing else in the message carries any risk.
            for v in [first, last] {
                guard let rem = ContextSignals.mediaRemainder(v), !rem.isEmpty else { continue }
                let (rb, rv) = scanVariants(rem)
                let rs = analyze(rv)
                if rb.level >= 1 || !rs.risk.isEmpty || rs.timeline || rs.tired {
                    out.mediaActivity = false
                }
            }
        }
        return out
    }

    /// `layer1._apply`: `min(max(level, floor), cap)`.
    static func apply(_ base: RawScan, _ ctx: ContextSignals.Assessment) -> Int {
        let level = max(base.level, ctx.floor)
        return ctx.cap.map { min(level, $0) } ?? level
    }

    static func contextBase(_ r: RawScan) -> ContextSignals.Base {
        .init(level: r.level, hits: r.hits, receivedThreat: r.receivedThreat, alwaysSerious: r.alwaysSerious)
    }
}
