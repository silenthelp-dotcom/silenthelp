import Foundation

enum CareKind: CaseIterable {
    case adolescents, general, community

    var label: String {
        switch self {
        case .adolescents: return "Therapists serving adolescents"
        case .general: return "General therapists"
        case .community: return "Community mental-health centers"
        }
    }

    /// Search phrase for Apple Maps.
    var mapsQuery: String {
        switch self {
        case .adolescents: return "licensed adolescent therapist"
        case .general: return "licensed therapist"
        case .community: return "community mental health center"
        }
    }
}

/// Builds external directory-search links only. Nothing here touches the network.
enum CareSearch {
    static let maxPlaceLength = 100
    static let disclaimer = "This builds a search. It doesn't verify therapists or openings."

    static let questionsToAsk = [
        "What does a session cost?",
        "Do you take my insurance?",
        "What age range do you work with?",
        "Do you offer telehealth?",
        "How long is the wait for a first appointment?",
        "What does a first session look like?",
    ]

    static func links(place: String, kind: CareKind) -> [(title: String, note: String, url: URL)] {
        let trimmed = String(place.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxPlaceLength))
        guard !trimmed.isEmpty else { return [] }
        let q = encode(trimmed)

        var out: [(title: String, note: String, url: URL)] = []
        // The locator ignores an sAddr query, so link to it plainly and say so.
        if let u = URL(string: "https://findtreatment.gov/locator") {
            out.append(("FindTreatment.gov", "National locator \u{2014} enter your location there", u))
        }

        let pt: String
        if let zip = zip(from: trimmed) {
            pt = "https://www.psychologytoday.com/us/therapists/\(zip)"
        } else {
            pt = "https://www.psychologytoday.com/us/therapists?search=\(q)"
        }
        // No adolescent filter: the one tried (?category=teen) 404s on the ZIP path form and no other
        // filter parameter could be confirmed. The kind steers the Apple Maps query instead.
        if let u = URL(string: pt) { out.append(("Psychology Today", "US listings near \(trimmed)", u)) }

        if let u = URL(string: "maps://?q=\(encode(kind.mapsQuery))&near=\(q)") {
            out.append(("Apple Maps", "Nearby on Apple Maps", u))
        }
        return out
    }

    /// Exactly 5 ASCII digits, or ZIP+4 ("12345-6789"); returns the first 5.
    static func zip(from s: String) -> String? {
        let b = Array(s.utf8)
        func digits(_ r: Range<Int>) -> Bool { r.allSatisfy { b[$0] >= 48 && b[$0] <= 57 } }
        if b.count == 5, digits(0..<5) { return s }
        if b.count == 10, digits(0..<5), b[5] == 45, digits(6..<10) { return String(s.prefix(5)) }
        return nil
    }

    private static let allowed: CharacterSet = {
        var c = CharacterSet.urlQueryAllowed
        c.remove(charactersIn: "&+=?")
        return c
    }()

    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
