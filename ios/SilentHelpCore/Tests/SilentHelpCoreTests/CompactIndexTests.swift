import XCTest
@testable import SilentHelpCore

final class CompactIndexTests: XCTestCase {
    func testSortedWordList() {
        let l = SortedWordList(data: Data("abc\nabcd\nbanana\nzed\n".utf8))
        for w in ["abc", "abcd", "banana", "zed"] { XCTAssertTrue(l.contains(w), w) }
        for w in ["", "ab", "abce", "a", "zee", "zedd", "banan", "abc\nabcd", "aaa", "zzz"] {
            XCTAssertFalse(l.contains(w), w)
        }
        XCTAssertFalse(SortedWordList(data: Data()).contains("a"))
    }

    func testSystemWordsMatchesBundledFile() throws {
        let sw = Layer1Bundle.shared.systemWords
        XCTAssertTrue(sw.contains("banana"))
        XCTAssertFalse(sw.contains("kms"))
    }

    /// The compact index returns exactly what layer1's dict-of-lists would.
    func testDeleteVariantIndexMatchesDictionary() {
        let d = PrepData.shared
        let keys = d.despaced.keys.filter { Py.len($0) >= 7 }
        var ref: [String: Set<String>] = [:]
        for k in keys {
            for v in TextPrep.deletes(k, Py.len(k) < 10 ? 1 : 2) { ref[v, default: []].insert(k) }
        }
        XCTAssertEqual(d.despacedDel.count, ref.values.reduce(0) { $0 + $1.count })
        for (v, ks) in ref { XCTAssertEqual(Set(d.despacedDel.candidates(v)), ks, v) }
        XCTAssertEqual(d.despacedDel.candidates("zzzzzzzzzz"), [])
        XCTAssertTrue(DeleteVariantIndex.isDeletion(Array("kilmself".unicodeScalars),
                                                    of: Array("killmyself".unicodeScalars), within: 2))
        XCTAssertFalse(DeleteVariantIndex.isDeletion(Array("kilmsel".unicodeScalars),
                                                     of: Array("killmyself".unicodeScalars), within: 2))
    }
}
