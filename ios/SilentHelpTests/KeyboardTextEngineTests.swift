import XCTest
@testable import SilentHelp

/// Text rules of the SilentHelp keyboard (pure; no extension needed).
final class KeyboardTextEngineTests: XCTestCase {
    typealias E = KeyboardTextEngine

    func testSentenceAutocap() {
        XCTAssertTrue(E.shouldCapitalize(before: "", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "Hi. ", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "Really?  ", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "Wow! ", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "He said \"no.\" ", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "line one\n", mode: .sentences))
        XCTAssertTrue(E.shouldCapitalize(before: "   ", mode: .sentences))
        XCTAssertFalse(E.shouldCapitalize(before: "hello ", mode: .sentences))
        XCTAssertFalse(E.shouldCapitalize(before: "Hi.", mode: .sentences))  // no space yet
        XCTAssertFalse(E.shouldCapitalize(before: "a, ", mode: .sentences))
        XCTAssertFalse(E.shouldCapitalize(before: "h", mode: .sentences))
    }

    func testOtherAutocapModes() {
        XCTAssertFalse(E.shouldCapitalize(before: "", mode: .none))
        XCTAssertTrue(E.shouldCapitalize(before: "abc", mode: .allCharacters))
        XCTAssertTrue(E.shouldCapitalize(before: "new ", mode: .words))
        XCTAssertFalse(E.shouldCapitalize(before: "new", mode: .words))
    }

    func testDoubleSpacePeriod() {
        var e = E()
        XCTAssertEqual(e.type(" ", before: "hello"), [.insert(" ")])
        XCTAssertEqual(e.type(" ", before: "hello "), [.delete(1), .insert(". ")])
        // A third space is a plain space.
        XCTAssertEqual(e.type(" ", before: "hello. "), [.insert(" ")])
    }

    func testDoubleSpaceNeedsAWordAndTwoTypedSpaces() {
        var e = E()
        _ = e.type(" ", before: "hi.")
        XCTAssertEqual(e.type(" ", before: "hi. "), [.insert(" ")], "no period after punctuation")
        e = E()
        _ = e.type("a", before: "")
        XCTAssertEqual(e.type(" ", before: "a "), [.insert(" ")], "the earlier space was not just typed")
        e = E()
        _ = e.type(" ", before: "ok")
        e.reset()  // backspace / cursor move in between
        XCTAssertEqual(e.type(" ", before: "ok "), [.insert(" ")])
        e = E()
        e.doubleSpacePeriod = false
        _ = e.type(" ", before: "ok")
        XCTAssertEqual(e.type(" ", before: "ok "), [.insert(" ")])
    }

    func testCurrentWord() {
        XCTAssertEqual(E.currentWord(before: "say helo"), "helo")
        XCTAssertEqual(E.currentWord(before: "I don't"), "don't")
        XCTAssertEqual(E.currentWord(before: "quote 'hi"), "hi")
        XCTAssertEqual(E.currentWord(before: "end. "), "")
        XCTAssertEqual(E.currentWord(before: ""), "")
    }

    func testReplaceWord() {
        XCTAssertEqual(E.replaceWord(before: "say helo", with: "hello"), [.delete(4), .insert("hello ")])
        XCTAssertEqual(E.replaceWord(before: "", with: "I"), [.insert("I ")])
    }

    func testWordDelete() {
        XCTAssertEqual(E.wordDeleteLength(before: "one two"), 3)
        XCTAssertEqual(E.wordDeleteLength(before: "one two  "), 5)
        XCTAssertEqual(E.wordDeleteLength(before: "end."), 1)
        XCTAssertEqual(E.wordDeleteLength(before: ""), 0)
    }

    func testNumbersPageReturnsToLetters() {
        XCTAssertTrue(E.returnsToLetters(typed: " ", previous: "!"))
        XCTAssertTrue(E.returnsToLetters(typed: "'", previous: "a"))
        XCTAssertFalse(E.returnsToLetters(typed: " ", previous: "5"))
        XCTAssertFalse(E.returnsToLetters(typed: "?", previous: "a"))
    }

    func testMatchCase() {
        XCTAssertEqual(E.matchCase("hello", like: "Helo"), "Hello")
        XCTAssertEqual(E.matchCase("hello", like: "HELO"), "HELLO")
        XCTAssertEqual(E.matchCase("hello", like: "helo"), "hello")
    }

    @MainActor
    func testLayoutMatchesApplePortraitGeometry() {
        // iPhone 15 Pro Max: 430 pt wide.
        let m = KeyboardMetrics(width: 430)
        let keys = KeyboardLayout.keys(page: .letters, kind: .text, globe: false, m: m)
        let q = keys.first { $0.kind == .char("q") }!.frame
        let p = keys.first { $0.kind == .char("p") }!.frame
        XCTAssertEqual(q.minX, 6.67, accuracy: 0.5)
        XCTAssertEqual(q.width, 35.67, accuracy: 0.5)
        XCTAssertEqual(p.maxX, 430 - 6.67, accuracy: 0.5)
        XCTAssertEqual(q.height, 44)
        XCTAssertEqual(m.barHeight + m.keysHeight, 44 + 8 + 176 + 34.5 + 7, accuracy: 0.01)
        // Hit zones tile each row with no gaps.
        let a = keys.first { $0.kind == .char("a") }!
        XCTAssertEqual(a.hit.minX, 0)
        let s = keys.first { $0.kind == .char("s") }!
        XCTAssertEqual(a.hit.maxX, s.hit.minX, accuracy: 0.001)
        XCTAssertEqual(KeyboardLayout.keys(page: .numbers, kind: .text, globe: false, m: m).filter { $0.row == 2 }.count, 7)
    }
}
