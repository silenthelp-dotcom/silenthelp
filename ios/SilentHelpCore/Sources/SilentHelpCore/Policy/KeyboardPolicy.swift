import Foundation

/// What the keyboard's strip above the keys shows.
public enum StripState: Equatable, Sendable {
    case hidden
    /// "Rough day? SilentHelp's here."
    case softCheck
    /// "Hey, do you want to send this?"
    case askBeforeSend
    /// "You've said this a lot lately — you good?"
    case checkIn

    public var message: String? {
        switch self {
        case .hidden: return nil
        case .softCheck: return "Rough day? SilentHelp's here."
        case .askBeforeSend: return "Hey, do you want to send this?"
        case .checkIn: return "You've said this a lot lately — you good?"
        }
    }
}

/// Maps a scan of what the user is typing to the keyboard strip.
public enum KeyboardPolicy {
    /// Only the tail of the text before the cursor is scanned (the fuzzy pass
    /// allocates per token; keyboard extensions have a tight memory limit).
    public static let maxScanCharacters = 280

    /// context_signals risk signals "I'm joking" can never hide, and that ask
    /// before send even at level 3.
    public static let hardSignals: Set<String> = ["plan", "means", "goodbye", "location", "explicit"]

    /// - `askBeforeSend`: tier 3 / level 4, or at level >= 2 a plan / means /
    ///   goodbye / location / explicit signal or a "not joking" marker (R15).
    /// - `softCheck`: level 3 otherwise.
    /// - `hidden` at <= 2 (always at <= 1), or when every hit is a phrase the
    ///   user marked "I'm joking" AND there is no real risk signal AND no strong
    ///   signal.
    /// - `checkIn` (joke trend due) only where the strip would otherwise be hidden.
    public static func strip(for r: ScanResult, jokedPatterns: Set<String>, checkInDue: Bool) -> StripState {
        let strong = hasStrongSignal(r)
        let joked = !r.hits.isEmpty && r.hits.allSatisfy { jokedPatterns.contains($0.phrase) }
            && !r.realRiskSignal && acceptsJoke(r)
        if !joked {
            if r.tier3 || r.level >= 4 || (strong && r.level >= 2) { return .askBeforeSend }
            // Any other non-joke database match gets the soft strip (even everyday stress).
            if r.level >= 1 && !r.isJoke { return .softCheck }
        }
        return checkInDue ? .checkIn : .hidden
    }

    /// What tapping "I'm joking" does on `strip`.
    public enum JokeTap: Equatable, Sendable {
        /// Check-in strip: record the joke day (and phrases when `acceptsJoke`), then re-scan.
        case record
        /// Soft (level-3) strip: hide it for the text being typed; nothing is recorded.
        case hideForCurrentText
        /// Ask-before-send (tier 3 / plan / means / ...): the strip keeps showing.
        case keepShowing
    }

    public static func jokeTap(strip: StripState, result r: ScanResult) -> JokeTap {
        switch strip {
        case .checkIn: return .record
        case .softCheck: return acceptsJoke(r) ? .hideForCurrentText : .keepShowing
        case .askBeforeSend, .hidden: return .keepShowing
        }
    }

    /// Whether "I'm joking" may record this result's phrases: never for tier 3
    /// or a strong (hard / "not joking") signal.
    public static func acceptsJoke(_ r: ScanResult) -> Bool {
        !r.tier3 && r.level < 4 && !hasStrongSignal(r)
    }

    static func hasStrongSignal(_ r: ScanResult) -> Bool { r.seriousMarker || hasHardSignal(r) }

    static func hasHardSignal(_ r: ScanResult) -> Bool {
        if !hardSignals.isDisjoint(with: r.riskSignals) { return true }
        // The synthetic context hit names the signals that raised the level
        // (including split-message / history ones): "means", "plan+means", ...
        return r.hits.contains { h in
            h.category == "context" && h.phrase.split(separator: "+").contains { hardSignals.contains(String($0)) }
        }
    }

    /// The last `maxScanCharacters` characters of `text`, starting at a word
    /// boundary when the cut lands mid-word.
    public static func scanWindow(_ text: String) -> String {
        guard text.count > maxScanCharacters else { return text }
        var tail = Substring(text.suffix(maxScanCharacters))
        let cutMidWord = !(text.dropLast(maxScanCharacters).last?.isWhitespace ?? true)
        if cutMidWord, let sp = tail.firstIndex(where: \.isWhitespace) {
            tail = tail[sp...]
        }
        return String(tail.drop(while: \.isWhitespace))
    }
}
