import XCTest
@testable import SilentHelpCore

final class KeyboardPolicyTests: XCTestCase {
    func strip(_ text: String, joked: Set<String> = [], due: Bool = false) -> StripState {
        KeyboardPolicy.strip(for: Detector.scan(text), jokedPatterns: joked, checkInDue: due)
    }

    func synthetic(level: Int, real: Bool = false, hits: [String] = ["x"], signals: [String] = [],
                   serious: Bool = false) -> ScanResult {
        ScanResult(level: level, tier3: level == 4, matched: !hits.isEmpty, categories: [],
                   hits: hits.map { Hit(phrase: $0, category: "c", tier: 1) },
                   isJoke: false, realRiskSignal: real, riskSignals: signals, seriousMarker: serious)
    }

    /// R15: a "not joking" marker is a strong signal.
    func testSeriousMarkerAsks() {
        let r = Detector.scan("nobody would miss me fr fr this isnt a joke")
        XCTAssertTrue(r.seriousMarker)
        XCTAssertGreaterThanOrEqual(r.level, 2)
        XCTAssertEqual(strip("nobody would miss me fr fr this isnt a joke"), .askBeforeSend)
        XCTAssertEqual(KeyboardPolicy.strip(for: synthetic(level: 2, serious: true), jokedPatterns: ["x"],
                                            checkInDue: false), .askBeforeSend)
        XCTAssertFalse(Detector.scan("hey whats up").seriousMarker)
    }

    /// Hard / serious signals ask only from level 2; below that any non-joke match gets the soft strip.
    func testStrongSignalsNeedLevelTwo() {
        for r in [synthetic(level: 1, signals: ["means"]), synthetic(level: 1, serious: true)] {
            XCTAssertEqual(KeyboardPolicy.strip(for: r, jokedPatterns: [], checkInDue: false), .softCheck)
        }
        XCTAssertEqual(KeyboardPolicy.strip(for: synthetic(level: 0, hits: [], serious: true), jokedPatterns: [],
                                            checkInDue: false), .hidden)
        XCTAssertEqual(KeyboardPolicy.strip(for: synthetic(level: 2, signals: ["plan"]), jokedPatterns: [],
                                            checkInDue: false), .askBeforeSend)
        XCTAssertEqual(KeyboardPolicy.strip(for: synthetic(level: 2), jokedPatterns: [], checkInDue: false), .softCheck)
    }

    /// Everyday stress gets the soft strip; jokes stay hidden.
    func testEverydayStressGetsSoftStrip() {
        XCTAssertEqual(KeyboardPolicy.strip(for: Detector.scan("im stressed"), jokedPatterns: [], checkInDue: false), .softCheck)
        XCTAssertEqual(KeyboardPolicy.strip(for: Detector.scan("im tired"), jokedPatterns: [], checkInDue: false), .softCheck)
        XCTAssertEqual(KeyboardPolicy.strip(for: Detector.scan("kms this test 💀"), jokedPatterns: [], checkInDue: false), .hidden)
        XCTAssertEqual(KeyboardPolicy.strip(for: Detector.scan("hey whats up"), jokedPatterns: [], checkInDue: false), .hidden)
    }

    /// "I'm joking" only records phrases for results without a strong signal.
    func testAcceptsJoke() {
        XCTAssertTrue(KeyboardPolicy.acceptsJoke(synthetic(level: 3)))
        XCTAssertFalse(KeyboardPolicy.acceptsJoke(synthetic(level: 3, signals: ["means"])))
        XCTAssertFalse(KeyboardPolicy.acceptsJoke(synthetic(level: 2, serious: true)))
        XCTAssertFalse(KeyboardPolicy.acceptsJoke(synthetic(level: 4)))
        XCTAssertFalse(KeyboardPolicy.acceptsJoke(Detector.scan("i have the pills saved up")))
    }

    func testJokeHidden() {
        XCTAssertTrue(Detector.scan("kms this test 💀").isJoke)
        XCTAssertEqual(strip("kms this test 💀"), .hidden)
    }

    func testMovieHidden() {
        XCTAssertEqual(strip("that movie killed me lmao"), .hidden)
        XCTAssertEqual(strip("hey whats up"), .hidden)
    }

    func testRealSignalAsks() {
        let r = Detector.scan("i have the pills saved up")
        XCTAssertTrue(r.realRiskSignal)
        XCTAssertTrue(r.riskSignals.contains("means"))
        XCTAssertEqual(strip("i have the pills saved up"), .askBeforeSend)
        XCTAssertEqual(strip("i want to die"), .askBeforeSend)  // tier 3
    }

    func testLevel3Soft() {
        XCTAssertEqual(Detector.scan("i feel worthless and hopeless").level, 3)
        XCTAssertEqual(strip("i feel worthless and hopeless"), .softCheck)
    }

    func testMeansHiddenBehindKeywordLevelStillAsks() {
        // keyword level is already 3, so no synthetic "context" hit carries the means signal
        XCTAssertEqual(strip("i feel worthless, i have the pills saved up"), .askBeforeSend)
    }

    func testJokedPatternSuppressed() {
        let r = synthetic(level: 3, hits: ["dying"])
        XCTAssertEqual(KeyboardPolicy.strip(for: r, jokedPatterns: [], checkInDue: false), .softCheck)
        XCTAssertEqual(KeyboardPolicy.strip(for: r, jokedPatterns: ["dying"], checkInDue: false), .hidden)
        // only some hits joked: still shown
        let two = synthetic(level: 3, hits: ["dying", "worthless"])
        XCTAssertEqual(KeyboardPolicy.strip(for: two, jokedPatterns: ["dying"], checkInDue: false), .softCheck)
    }

    func testJokedPatternNeverSuppressesMeans() {
        let r = Detector.scan("i have the pills saved up")
        let all = Set(r.hits.map(\.phrase))
        XCTAssertEqual(KeyboardPolicy.strip(for: r, jokedPatterns: all, checkInDue: false), .askBeforeSend)
        // plan / goodbye signals, even with realRiskSignal off
        for s in ["plan", "means", "goodbye"] {
            let x = synthetic(level: 3, hits: ["x"], signals: [s])
            XCTAssertEqual(KeyboardPolicy.strip(for: x, jokedPatterns: ["x"], checkInDue: false), .askBeforeSend, s)
        }
        // tier 3 with real risk
        let k = Detector.scan("kms lol")
        XCTAssertTrue(k.tier3)
        XCTAssertEqual(KeyboardPolicy.strip(for: k, jokedPatterns: Set(k.hits.map(\.phrase)), checkInDue: false),
                       .askBeforeSend)
        // level 3 with real risk (keyword evidence) is not suppressed by recorded phrases either
        let w = Detector.scan("i feel worthless and hopeless")
        XCTAssertEqual(KeyboardPolicy.strip(for: w, jokedPatterns: Set(w.hits.map(\.phrase)), checkInDue: false),
                       .softCheck)
    }

    /// M5: "I'm joking" on a soft strip hides it for the current text without recording; it was a
    /// no-op before (phrases recorded, strip still shown). Strong strips keep showing.
    func testJokeTapPerStrip() {
        let w = Detector.scan("i feel worthless and hopeless")
        XCTAssertEqual(KeyboardPolicy.jokeTap(strip: .softCheck, result: w), .hideForCurrentText)
        let pills = Detector.scan("i have the pills saved up")
        XCTAssertEqual(KeyboardPolicy.jokeTap(strip: .askBeforeSend, result: pills), .keepShowing)
        let kms = Detector.scan("kms lol")
        XCTAssertEqual(KeyboardPolicy.jokeTap(strip: .askBeforeSend, result: kms), .keepShowing)
        for s in ["plan", "means", "goodbye"] {
            XCTAssertEqual(KeyboardPolicy.jokeTap(strip: .softCheck, result: synthetic(level: 3, hits: ["x"], signals: [s])),
                           .keepShowing, s)
        }
        XCTAssertEqual(KeyboardPolicy.jokeTap(strip: .checkIn, result: Detector.scan("kms this test 💀")), .record)
    }

    func testCheckInOnlyWhenOtherwiseHidden() {
        XCTAssertEqual(strip("hey whats up", due: true), .checkIn)
        XCTAssertEqual(strip("kms this test 💀", due: true), .checkIn)
        XCTAssertEqual(strip("i have the pills saved up", due: true), .askBeforeSend)
        XCTAssertEqual(strip("i feel worthless and hopeless", due: true), .softCheck)
    }

    func testScanWindowCapsInput() {
        XCTAssertEqual(KeyboardPolicy.scanWindow("short text"), "short text")
        let long = String(repeating: "abcdefghi ", count: 100) + "i have the pills saved up"
        let w = KeyboardPolicy.scanWindow(long)
        XCTAssertLessThanOrEqual(w.count, KeyboardPolicy.maxScanCharacters)
        XCTAssertTrue(w.hasSuffix("i have the pills saved up"))
        XCTAssertFalse(w.hasPrefix(" "))
        XCTAssertTrue(w.hasPrefix("abcdefghi"))  // no half-word at the cut
    }
}
