import Foundation
import XCTest
@testable import SilentHelpCore

/// Python's `layer1._scan_core` on every normalized / de-obfuscated / de-filled
/// prep text, exported by `ios/tools/export_layer1.py` into `Fixtures/raw.json`.
private struct RawRow: Decodable {
    struct Expected: Decodable {
        let level: Int
        let tier3: Bool
        let categories: [String]
        let hits: [Hit]
        let joking: Bool
        let receivedThreat: Bool
        let alwaysSerious: Bool

        enum CodingKeys: String, CodingKey {
            case level, tier3, categories, hits, joking
            case receivedThreat = "received_threat", alwaysSerious = "always_serious"
        }
    }
    let id: String
    let text: String
    let expected: Expected
}

final class KeywordScanTests: XCTestCase {
    private func rows() throws -> [RawRow] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/raw", withExtension: "json"))
        return try JSONDecoder().decode([RawRow].self, from: Data(contentsOf: url))
    }

    func testRawScanMatchesPython() throws {
        let all = try rows()
        XCTAssertGreaterThan(all.count, 400)
        var failures = 0
        for r in all {
            let got = KeywordScan.scanCore(r.text)
            let e = r.expected
            let ok = got.level == e.level && got.tier3 == e.tier3
                && Set(got.hits.map(\.phrase)) == Set(e.hits.map(\.phrase))
                && got.hits == e.hits && got.categories == e.categories
                && got.joking == e.joking && got.receivedThreat == e.receivedThreat
                && got.alwaysSerious == e.alwaysSerious
            if !ok {
                failures += 1
                XCTFail("""
                \(r.id) \(r.text.debugDescription)
                  python: level=\(e.level) tier3=\(e.tier3) cats=\(e.categories) joking=\(e.joking) \
                threat=\(e.receivedThreat) serious=\(e.alwaysSerious) hits=\(e.hits)
                  swift:  level=\(got.level) tier3=\(got.tier3) cats=\(got.categories) joking=\(got.joking) \
                threat=\(got.receivedThreat) serious=\(got.alwaysSerious) hits=\(got.hits)
                """)
            }
        }
        print("raw scan parity: \(all.count - failures)/\(all.count)")
    }
}
