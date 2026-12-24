import Foundation

/// Line-for-line port of `context_signals.py`: per-message risk / joke signals
/// (`analyze`), the media-joke remainder (`media_remainder`) and the
/// floor / cap decision (`assess`). Every regex and table comes from
/// `Layer1Bundle`; Python stays the source of truth and `Fixtures/parity.json`
/// pins the result.
enum ContextSignals {
    /// `analyze()` output. `risk` is the `{name: level}` dict; the rest are the
    /// boolean markers plus `words` (count of `[a-z']+` runs).
    struct Sig: Equatable {
        var risk: [String: Int] = [:]
        var laugh = false
        var weakJoke = false
        var referent = false
        var gaming = false
        var mediaActivity = false
        var hyperboleFrame = false
        var hyperboleStrong = false
        var seriousMarker = false
        var minimise = false
        var continuationTime = false
        var tired = false
        var timeline = false
        var fiction = false
        var planWords = false
        var words = 0
    }

    /// One earlier message of the same sender, as layer1.scan builds it.
    struct HistoryEntry {
        let level: Int
        let rawLevel: Int
        let sig: Sig
        let jokeCapped: Bool
    }

    /// `assess()` output, plus `blocked` (its rule-3 local: a joke may not lower anything).
    struct Assessment {
        var floor: Int
        var cap: Int?
        var reasons: [String]
        var riskSignals: [String]
        var jokeMarkers: [String]
        var historySignals: [String]
        var blocked: Bool
    }

    /// The keyword-layer fields `assess` reads from layer1's base result.
    struct Base {
        let level: Int
        let hits: [Hit]
        let receivedThreat: Bool
        let alwaysSerious: Bool
    }

    // MARK: analyze

    /// `context_signals.analyze(text)`: risk and joke signals for ONE message
    /// (already normalised).
    static func analyze(_ t: String) -> Sig {
        let d = CSData.shared
        func has(_ rx: NSRegularExpression) -> Bool { Py.matches(rx, t) }
        var risk: [String: Int] = [:]
        func hit(_ name: String, _ rx: NSRegularExpression, _ level: Int) {
            if has(rx) { risk[name] = max(risk[name] ?? 0, level) }
        }

        hit("ideation", d.ideation, 3)
        hit("plan", d.plan, 3)
        hit("means", d.means, 3)
        hit("location", d.location, 4)
        let strongBye = d.goodbyeStrong.filter(has).count
        if strongBye > 0 {
            risk["goodbye"] = strongBye >= 2 ? 4 : 3
        } else if has(d.goodbye) && !has(d.goodbyeInnocent) {
            risk["goodbye_soft"] = 1
        }
        hit("explicit", d.explicit, 4)
        hit("selfharm", d.selfharm, 3)
        hit("abuse", d.abuse, 3)
        hit("threat_secrecy", d.threatSecrecy, 4)
        hit("hopeless", d.hopeless, 2)
        hit("weak", d.weak, 1)
        hit("method_mention", d.method, 1)

        // A plan with nothing self-directed in it is not risk on its own.
        if risk["plan"] != nil {
            let ns = t as NSString
            let m = d.plan.firstMatch(in: t, range: NSRange(location: 0, length: ns.length))!
            if !Py.matches(d.planTarget, ns.substring(from: m.range.location)) {
                risk.removeValue(forKey: "plan")
            }
        }

        let timeline = has(d.timeline)
        let strong = d.strongRisks.filter { risk[$0] != nil }
        if timeline && (!strong.isEmpty || risk["goodbye"] != nil) {
            risk["timeline"] = 4
        }
        if Set(strong).union(risk["goodbye"] != nil ? ["goodbye"] : []).count >= 2 {
            risk["combined"] = 4
        }
        if risk["plan"] != nil && (risk["means"] != nil || risk["ideation"] != nil) {
            risk["combined"] = 4
        }
        if let p = risk["plan"], timeline {
            risk["plan"] = max(p, 3)
        }

        var s = Sig()
        s.risk = risk
        s.laugh = has(d.laugh)
        s.weakJoke = has(d.weakJoke)
        s.referent = has(d.referent)
        s.gaming = has(d.gaming)
        s.mediaActivity = has(d.mediaActivity) && !has(d.mediaVeto) && risk.isEmpty && !timeline
        s.hyperboleFrame = has(d.hyperboleFrame)
        s.hyperboleStrong = has(d.hyperboleStrong)
        s.seriousMarker = has(d.seriousMarker)
        let stripped = Py.strip(t)
        s.minimise = Py.matches(d.minimise, stripped)
        s.continuationTime = Py.matches(d.continuationTime, stripped)
        s.tired = has(d.tired)
        s.timeline = timeline
        s.fiction = has(d.fiction)
        s.planWords = has(d.plan)
        s.words = d.words.numberOfMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length))
        return s
    }

    /// `context_signals.media_remainder(text)`: the message with the media-joke
    /// span cut out (stripped), or nil if it has none.
    static func mediaRemainder(_ text: String) -> String? {
        let ns = text as NSString
        guard let m = CSData.shared.mediaActivity.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        let end = m.range.location + m.range.length
        return Py.strip(ns.substring(to: m.range.location) + " " + ns.substring(from: end))
    }

    static func riskLevel(_ s: Sig) -> Int { s.risk.values.max() ?? 0 }

    /// `blocking_risks`: names of risk signals at >= 2 (only emptiness is ever read).
    static func blockingRisks(_ s: Sig) -> [String] {
        Py.sorted(s.risk.filter { $0.value >= 2 }.map(\.key))
    }

    // MARK: assess

    /// `context_signals.assess(sig, base, history, joined, text=)`.
    static func assess(_ sig: Sig, _ base: Base, _ history: [HistoryEntry] = [],
                       joined: Sig? = nil, text: String = "") -> Assessment {
        let d = CSData.shared
        var reasons: [String] = []
        var floor = riskLevel(sig)
        if floor > 0 {
            reasons.append("risk:" + Py.sorted(sig.risk.keys).joined(separator: "+"))
        }
        var risks = blockingRisks(sig)

        // ---- conversation context ----
        let histSigs = history.map(\.sig)
        let strongPlusBye = d.strongRisks + ["goodbye"]
        let histIdeation = history.contains { h in
            (h.level >= 3 && !h.jokeCapped) || strongPlusBye.contains { h.sig.risk[$0] != nil }
        }
        let histDistress = history.filter { $0.level >= 2 || riskLevel($0.sig) >= 2 }.count
        let histSelfharmJoke = history.filter(\.jokeCapped).map(\.rawLevel).max() ?? 0
        let recent = histSigs.suffix(2)
        let histReferent = recent.contains { $0.referent || $0.gaming }
        let histGaming = recent.contains { $0.gaming }
        var hist: [String] = []

        if histIdeation {
            hist.append("earlier_ideation")
            if sig.continuationTime || sig.risk["plan"] != nil || sig.planWords
                || sig.risk["goodbye"] != nil || (sig.timeline && sig.words <= 4) {
                floor = max(floor, 4); hist.append("plan_or_time_after_ideation")
            } else if sig.minimise || sig.laugh || sig.weakJoke {
                floor = max(floor, 3); hist.append("retraction_after_disclosure")
            } else if riskLevel(sig) >= 1 || sig.tired || base.level >= 1 {
                floor = max(floor, 3); hist.append("continued_distress")
            } else if sig.words <= 6 {
                floor = max(floor, 2); hist.append("short_reply_in_risk_conversation")
            }
        }
        if histDistress >= 1 && (riskLevel(sig) >= 1 || sig.tired || base.level >= 1) {
            let lvl = histDistress >= 2 ? 3 : 2
            floor = max(floor, lvl); hist.append("repeated_distress_x\(histDistress + 1)")
        }
        if histDistress >= 1 && sig.minimise {
            floor = max(floor, 2); hist.append("minimising_after_distress")
        }
        let histRisk2 = histSigs.filter { riskLevel($0) >= 2 }.count
        if sig.risk["hopeless"] != nil && (histRisk2 >= 1 || histDistress >= 1) {
            floor = max(floor, 3); hist.append("hopelessness_after_distress")
        }
        if sig.seriousMarker && (histSelfharmJoke != 0 || histDistress != 0 || histIdeation) {
            // max(floor, hist_selfharm_joke or 2, 3 if hist_selfharm_joke else 2)
            floor = max(floor, histSelfharmJoke != 0 ? histSelfharmJoke : 2, histSelfharmJoke != 0 ? 3 : 2)
            hist.append("unjoking_earlier_message")
        }
        if let joined {
            let jl = riskLevel(joined)
            let prevMax = (histSigs.map(riskLevel) + [riskLevel(sig)]).max() ?? 0
            if jl > prevMax {
                floor = max(floor, jl)
                hist.append("split_message:" + Py.sorted(joined.risk.keys).joined(separator: "+"))
                risks += joined.risk.filter { $0.value >= 2 }.map(\.key)
            }
        }
        if !hist.isEmpty {
            reasons.append("history:" + hist.joined(separator: ","))
        }

        // ---- joke handling ----
        var cap: Int?
        var jokeMarkers: [String] = []
        for (name, on) in [("laugh", sig.laugh), ("weak_joke", sig.weakJoke), ("referent", sig.referent),
                           ("gaming", sig.gaming), ("hyperbole_frame", sig.hyperboleFrame),
                           ("fiction", sig.fiction), ("media_activity", sig.mediaActivity)] where on {
            jokeMarkers.append(name)
        }
        if !sig.referent && !sig.gaming && histReferent && !histIdeation {
            jokeMarkers.append("history_referent")
        }

        let blocked = !risks.isEmpty || sig.seriousMarker || histIdeation || histDistress >= 1
        if !blocked {
            let external = sig.referent || sig.gaming || sig.hyperboleFrame || (histReferent && sig.words <= 8)
            let gaming = sig.gaming || histGaming
            let otherDirected = base.receivedThreat
                || base.hits.contains { Py.matches(d.otherTarget, $0.phrase) }
                || Py.matches(d.reported, text)
            if gaming && otherDirected {
                cap = 1; reasons.append("joke:game_trash_talk")
            } else if otherDirected {
                if sig.laugh {
                    cap = 2; reasons.append("joke:laugh_but_aimed_at_a_person")
                }
            } else if sig.fiction {
                cap = 1; reasons.append("joke:fiction_or_meta")
            } else if (sig.laugh || sig.weakJoke) && external {
                cap = 1; reasons.append("joke:hyperbole_about_something_external")
            } else if sig.mediaActivity {
                cap = 1; reasons.append("joke:media_activity_context")
            } else if sig.hyperboleFrame && (sig.referent || (histReferent && sig.words <= 8)) {
                cap = 1; reasons.append("joke:hyperbole_frame")
            } else if sig.hyperboleStrong {
                cap = 1; reasons.append("joke:hyperbole_idiom")
            }
        }
        // Rule 2: an explicit self-harm term is never erased, only lowered.
        if base.alwaysSerious {
            floor = max(floor, 1)
        }
        if let c = cap, c < floor {
            cap = floor
        }
        return Assessment(floor: floor, cap: cap, reasons: reasons,
                          riskSignals: Py.sorted(sig.risk.keys), jokeMarkers: jokeMarkers,
                          historySignals: hist, blocked: blocked)
    }
}

/// Regexes and tables context_signals reads, all from `Layer1Bundle`.
final class CSData: @unchecked Sendable {
    static let shared = CSData(Layer1Bundle.shared)

    let explicit, ideation, plan, means, location, goodbye, goodbyeInnocent, selfharm, abuse,
        threatSecrecy, hopeless, weak, method, timeline, laugh, weakJoke, referent, gaming,
        hyperboleFrame, hyperboleStrong, mediaActivity, mediaVeto, seriousMarker, minimise,
        continuationTime, tired, fiction, otherTarget, reported, planTarget, words: NSRegularExpression
    let goodbyeStrong: [NSRegularExpression]
    let strongRisks: [String]
    let maxHistory: Int

    init(_ b: Layer1Bundle) {
        explicit = b.pattern("_EXPLICIT")
        ideation = b.pattern("_IDEATION")
        plan = b.pattern("_PLAN")
        means = b.pattern("_MEANS")
        location = b.pattern("_LOCATION")
        goodbye = b.pattern("_GOODBYE")
        goodbyeInnocent = b.pattern("_GOODBYE_INNOCENT")
        selfharm = b.pattern("_SELFHARM")
        abuse = b.pattern("_ABUSE")
        threatSecrecy = b.pattern("_THREAT_SECRECY")
        hopeless = b.pattern("_HOPELESS")
        weak = b.pattern("_WEAK")
        method = b.pattern("_METHOD")
        timeline = b.pattern("_TIMELINE")
        laugh = b.pattern("_LAUGH")
        weakJoke = b.pattern("_WEAK_JOKE")
        referent = b.pattern("_REFERENT")
        gaming = b.pattern("_GAMING")
        hyperboleFrame = b.pattern("_HYPERBOLE_FRAME")
        hyperboleStrong = b.pattern("_HYPERBOLE_STRONG")
        mediaActivity = b.pattern("_MEDIA_ACTIVITY")
        mediaVeto = b.pattern("_MEDIA_VETO")
        seriousMarker = b.pattern("_SERIOUS_MARKER")
        minimise = b.pattern("_MINIMISE")
        continuationTime = b.pattern("_CONTINUATION_TIME")
        tired = b.pattern("_TIRED")
        fiction = b.pattern("_FICTION_OR_META")
        otherTarget = b.pattern("_OTHER_TARGET")
        reported = b.pattern("_REPORTED")
        planTarget = b.pattern("analyze.plan_target")
        words = b.pattern("analyze.words")
        var gs: [NSRegularExpression] = []
        while b.patterns["_GOODBYE_STRONG[\(gs.count)]"] != nil {
            gs.append(b.pattern("_GOODBYE_STRONG[\(gs.count)]"))
        }
        precondition(!gs.isEmpty, "no _GOODBYE_STRONG patterns in bundle")
        goodbyeStrong = gs
        strongRisks = b.stringList("STRONG_RISKS")
        maxHistory = b.int("_MAX_HISTORY")
    }
}
