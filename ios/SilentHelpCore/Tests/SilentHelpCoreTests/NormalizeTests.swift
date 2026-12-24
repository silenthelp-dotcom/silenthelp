import Foundation
import XCTest
@testable import SilentHelpCore

/// Python's `layer1._normalize` / `_deobfuscate` / `_defill` output, exported by
/// `ios/tools/export_layer1.py` into `Fixtures/prep.json`.
private struct PrepRow: Decodable {
    let input: String
    let normalized: String
    let deobfuscated: String
    let defilled: String
}

/// Strict equality: same code points in the same order. Swift's `==` on String
/// treats canonically-equivalent strings as equal, which would hide NFC/NFD slips.
private func same(_ a: String, _ b: String) -> Bool {
    Array(a.unicodeScalars) == Array(b.unicodeScalars)
}

final class NormalizeTests: XCTestCase {
    private func loadRows() throws -> [PrepRow] {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "prep", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([PrepRow].self, from: Data(contentsOf: url))
    }

    func testPrepMatchesPython() throws {
        let rows = try loadRows()
        XCTAssertGreaterThan(rows.count, 300)
        var bad = 0
        for r in rows {
            let n = TextPrep.normalize(r.input)
            let d = TextPrep.deobfuscate(n)
            let f = TextPrep.defill(d)
            if !same(n, r.normalized) {
                bad += 1
                XCTFail("normalize \(r.input.debugDescription): got \(n.debugDescription) want \(r.normalized.debugDescription)")
            } else if !same(d, r.deobfuscated) {
                bad += 1
                XCTFail("deobfuscate \(n.debugDescription): got \(d.debugDescription) want \(r.deobfuscated.debugDescription)")
            } else if !same(f, r.defilled) {
                bad += 1
                XCTFail("defill \(d.debugDescription): got \(f.debugDescription) want \(r.defilled.debugDescription)")
            }
        }
        print("prep parity: \(rows.count - bad)/\(rows.count)")
    }

    func testAllBundlePatternsCompile() {
        let b = Layer1Bundle.shared
        for name in b.patterns.keys.sorted() {
            _ = b.pattern(name)  // traps on an ICU syntax error
        }
        XCTAssertEqual(b.patterns.count, 66)  // 64 module-level + 2 inline (analyze.plan_target, analyze.words)
    }

    func testTablesExported() {
        let b = Layer1Bundle.shared
        XCTAssertEqual(b.stringMap("_SLANG_TOKENS")["kys"], "kill yourself")
        XCTAssertEqual(b.stringMap("_LEET")["0"], "o")
        XCTAssertTrue(b.stringSet("_TYPO_VOCAB").contains("suicide"))
        XCTAssertEqual(b.intMap("_FUZZY_WORDS")["depressed"], 3)
    }

    func testCorrectTypos() {
        XCTAssertEqual(TextPrep.correctTypos("depresed"), "depressed")
        XCTAssertEqual(TextPrep.correctTypos("skill"), "skill")
    }
}
