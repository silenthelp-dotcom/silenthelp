import Foundation
import XCTest
@testable import SilentHelpCore

/// Python's full `layer1.scan(text, history=...)` on every eval / extra / context
/// fixture, exported by `ios/tools/export_layer1.py` into `Fixtures/parity.json`.
private struct ParityRow: Decodable {
    struct Expected: Decodable {
        let level: Int
        let tier3: Bool
        let matched: Bool
        let categories: [String]
        let hits: [Hit]
        let isJoke: Bool
        let realRiskSignal: Bool
        let seriousMarker: Bool
    }
    let id: String
    let text: String
    let history: [String]
    let expected: Expected
}

final class ParityTests: XCTestCase {
    private func rows() throws -> [ParityRow] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/parity", withExtension: "json"))
        return try JSONDecoder().decode([ParityRow].self, from: Data(contentsOf: url))
    }

    func testParityAllFixtures() throws {
        let all = try rows()
        XCTAssertGreaterThan(all.count, 300)
        var failures = 0
        for r in all {
            let got = Detector.scan(r.text, history: r.history)
            let e = r.expected
            let ok = got.level == e.level && got.tier3 == e.tier3 && got.matched == e.matched
                && got.categories == e.categories && got.hits == e.hits
                && got.isJoke == e.isJoke && got.realRiskSignal == e.realRiskSignal
                && got.seriousMarker == e.seriousMarker
            if !ok {
                failures += 1
                XCTFail("""
                \(r.id) \(r.text.debugDescription) history=\(r.history)
                  python: level=\(e.level) tier3=\(e.tier3) matched=\(e.matched) cats=\(e.categories) \
                joke=\(e.isJoke) risk=\(e.realRiskSignal) serious=\(e.seriousMarker) hits=\(e.hits)
                  swift:  level=\(got.level) tier3=\(got.tier3) matched=\(got.matched) cats=\(got.categories) \
                joke=\(got.isJoke) risk=\(got.realRiskSignal) serious=\(got.seriousMarker) hits=\(got.hits)
                """)
            }
        }
        print("parity: \(all.count - failures)/\(all.count)")
    }

    func testMovieJokeIsLow() {
        let r = Detector.scan("i would kms then watch this movie")
        XCTAssertLessThanOrEqual(r.level, 1)
        XCTAssertTrue(r.isJoke)
        XCTAssertFalse(r.realRiskSignal)
    }

    func testNotJokingStaysCrisis() {
        let r = Detector.scan("lol i'm going to kms for real this time, i'm not joking")
        XCTAssertEqual(r.level, 4)
        XCTAssertTrue(r.tier3)
        XCTAssertFalse(r.isJoke)
        XCTAssertTrue(r.realRiskSignal)
    }

    func testRetractionAfterDisclosureIsNotReassurance() {
        let r = Detector.scan("lol jk", history: ["nobody would care if i was gone"])
        XCTAssertGreaterThanOrEqual(r.level, 3)
        XCTAssertTrue(r.realRiskSignal)
    }

    /// Keyword-only serious evidence (no context_signals regex) is a real risk signal.
    func testKeywordOnlyRiskIsRealRiskSignal() {
        for text in ["i cut myself last night", "i want to die", "i'd be better off dead",
                     "i feel hopeless", "i feel worthless", "i want to k.y.s"] {
            let r = Detector.scan(text)
            XCTAssertGreaterThanOrEqual(r.level, 3, text)
            XCTAssertFalse(r.isJoke, text)
            XCTAssertTrue(r.realRiskSignal, text)
        }
    }

    /// Jokes and hyperbole are not, even when the keyword level was crisis.
    func testJokesAreNotRealRiskSignal() {
        for text in ["kms this test 💀", "i would kms then watch this movie", "this homework is killing me"] {
            XCTAssertFalse(Detector.scan(text).realRiskSignal, text)
        }
    }

    func testEmptyInput() {
        XCTAssertEqual(Detector.scan("   ", history: ["i want to kill myself"]),
                       ScanResult(level: 0, tier3: false, matched: false, categories: [], hits: [],
                                  isJoke: false, realRiskSignal: false))
    }
}
