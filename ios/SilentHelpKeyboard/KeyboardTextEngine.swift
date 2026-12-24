// Compiled into the extension, and into the app only for DEBUG (preview + unit tests).
#if SILENTHELP_KEYBOARD || DEBUG
import Foundation

enum AutocapMode: Sendable { case none, words, sentences, allCharacters }

/// Text rules of the iOS keyboard, without UIKit so they can be unit tested:
/// auto-capitalization, double-space period, the word being typed, and when
/// the 123 page falls back to letters. Works on the text before the cursor.
struct KeyboardTextEngine {
    enum Edit: Equatable {
        case delete(Int)
        case insert(String)
    }

    var doubleSpacePeriod = true
    /// The previous key was a typed space (double-space period only follows a typed space).
    private(set) var lastWasSpace = false

    /// Edits for a key press of `s` (already cased) with `before` = text before the cursor.
    mutating func type(_ s: String, before: String) -> [Edit] {
        if s == " " {
            if doubleSpacePeriod, lastWasSpace, Self.endsWithDoubleSpaceTrigger(before) {
                lastWasSpace = false  // a third space is just a space
                return [.delete(1), .insert(". ")]
            }
            lastWasSpace = true
            return [.insert(" ")]
        }
        lastWasSpace = false
        return [.insert(s)]
    }

    /// Backspace, a cursor move, or any other edit ends a double-space sequence.
    mutating func reset() { lastWasSpace = false }

    /// "word " (a letter, digit or closing quote/bracket before one space).
    static func endsWithDoubleSpaceTrigger(_ before: String) -> Bool {
        guard before.hasSuffix(" ") else { return false }
        let rest = before.dropLast()
        guard let c = rest.last else { return false }
        return c.isLetter || c.isNumber || ")]\"'’”".contains(c)
    }

    /// Whether the next letter should be capitalized (iOS shift-on).
    static func shouldCapitalize(before: String, mode: AutocapMode) -> Bool {
        switch mode {
        case .none: return false
        case .allCharacters: return true
        case .words:
            guard let last = before.last else { return true }
            return last.isWhitespace
        case .sentences:
            guard let last = before.last else { return true }
            if last.isNewline { return true }
            guard last == " " else { return false }
            var tail = before.reversed().drop(while: { $0 == " " })[...]
            guard let first = tail.first else { return true }  // only spaces so far
            if first.isNewline { return true }
            // Closing quotes / brackets after the sentence end: `He said "Hi." `
            tail = tail.drop(while: { ")]\"'’”".contains($0) })
            guard let end = tail.first else { return false }
            return ".!?".contains(end)
        }
    }

    /// The word being typed: trailing letters, digits and apostrophes.
    static func currentWord(before: String) -> String {
        var chars: [Character] = []
        for c in before.reversed() {
            guard c.isLetter || c.isNumber || c == "'" || c == "’" else { break }
            chars.append(c)
        }
        // A leading apostrophe is a quote mark, not part of the word.
        while let f = chars.last, f == "'" || f == "’" { chars.removeLast() }
        return String(chars.reversed())
    }

    /// Characters a word-delete removes: trailing spaces plus the word before
    /// them (or one punctuation mark), like holding delete on iOS.
    static func wordDeleteLength(before: String) -> Int {
        var n = 0
        var chars = before.reversed()[...]
        while let c = chars.first, c == " " { n += 1; chars = chars.dropFirst() }
        var word = 0
        while let c = chars.first, c.isLetter || c.isNumber || c == "'" || c == "’" {
            word += 1; chars = chars.dropFirst()
        }
        if word == 0, !chars.isEmpty { word = 1 }
        return n + word
    }

    /// Edits that replace the current word with `word` and a trailing space
    /// (tapping a suggestion).
    static func replaceWord(before: String, with word: String) -> [Edit] {
        let current = currentWord(before: before)
        var edits: [Edit] = []
        if !current.isEmpty { edits.append(.delete(current.count)) }
        edits.append(.insert(word + " "))
        return edits
    }

    /// Like iOS: on the 123 / #+= page, a space after punctuation or an
    /// apostrophe returns to letters; digits keep the page.
    static func returnsToLetters(typed: String, previous: Character?) -> Bool {
        if typed == "'" { return true }
        guard typed == " ", let previous else { return false }
        return !previous.isNumber && !previous.isWhitespace
    }

    /// Matches the case of a suggestion to what was typed ("Hel" → "Hello").
    static func matchCase(_ suggestion: String, like typed: String) -> String {
        guard let f = typed.first, f.isUppercase else { return suggestion }
        if typed.count > 1, typed == typed.uppercased() { return suggestion.uppercased() }
        return suggestion.prefix(1).uppercased() + suggestion.dropFirst()
    }
}
#endif
