// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import UIKit

/// One cell of the suggestion bar. `text` is shown; tapping replaces the word
/// being typed with `word` and a space.
struct Suggestion: Equatable {
    let text: String
    let word: String
}

/// Offline word suggestions from UITextChecker (no Full Access, no network,
/// nothing learned or stored). Completions for a correctly spelled prefix,
/// spelling guesses for a misspelled word.
@MainActor
final class Speller {
    private lazy var checker = UITextChecker()

    static func language(_ primary: String?) -> String {
        let available = UITextChecker.availableLanguages
        let want = (primary ?? "en_US").replacingOccurrences(of: "-", with: "_")
        if available.contains(want) { return want }
        if let base = want.split(separator: "_").first,
           let match = available.first(where: { $0.hasPrefix(base + "_") || $0 == String(base) }) { return match }
        return "en_US"
    }

    /// Up to three cells: the typed word in quotes, then two alternatives.
    func suggestions(word: String, sentenceStart: Bool, language: String) -> [Suggestion] {
        guard !word.isEmpty else {
            return sentenceStart ? ["I", "The", "I'm"].map { Suggestion(text: $0, word: $0) } : []
        }
        let ns = word as NSString
        let range = NSRange(location: 0, length: ns.length)
        let misspelled = word.count > 1 && checker.rangeOfMisspelledWord(
            in: word, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound
        var pool: [String] = []
        if misspelled {
            // Guesses that only add letters ("helo" → "hello") first, like iOS.
            let guesses = checker.guesses(forWordRange: range, in: word, language: language) ?? []
            pool += guesses.filter { Self.contains(lower: word.lowercased(), in: $0.lowercased()) }
            pool += guesses
        }
        pool += checker.completions(forPartialWordRange: range, in: word, language: language) ?? []
        var picks: [String] = []
        let lower = word.lowercased()
        for c in pool where picks.count < 2 {
            let cased = KeyboardTextEngine.matchCase(c, like: word)
            if c.lowercased() != lower, !picks.contains(cased) { picks.append(cased) }
        }
        return [Suggestion(text: "\u{201C}\(word)\u{201D}", word: word)] + picks.map { Suggestion(text: $0, word: $0) }
    }
}

extension Speller {
    /// Whether `typed` is a subsequence of `word`.
    nonisolated static func contains(lower typed: String, in word: String) -> Bool {
        var it = word.makeIterator()
        for c in typed {
            var found = false
            while let w = it.next() { if w == c { found = true; break } }
            if !found { return false }
        }
        return true
    }
}

/// The iOS predictive bar: three cells split by hairlines, on the keyboard's
/// own (system glass) background.
@MainActor
final class SuggestionBar: UIView {
    private var cells: [UIButton] = []
    private var seps: [UIView] = []
    private var items: [Suggestion] = []
    var onPick: ((Suggestion) -> Void)?
    var palette = KeyPalette(dark: true) { didSet { apply() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for i in 0..<3 {
            let b = UIButton(type: .custom)
            b.titleLabel?.font = .systemFont(ofSize: 17)
            b.titleLabel?.lineBreakMode = .byTruncatingMiddle
            b.layer.cornerRadius = 8
            b.layer.cornerCurve = .continuous
            b.tag = i
            b.addAction(UIAction { [weak self] _ in self?.tap(i) }, for: .touchUpInside)
            b.addAction(UIAction { [weak self] a in self?.highlight(a.sender as? UIButton, true) }, for: .touchDown)
            for e: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit] {
                b.addAction(UIAction { [weak self] a in self?.highlight(a.sender as? UIButton, false) }, for: e)
            }
            addSubview(b)
            cells.append(b)
        }
        for _ in 0..<2 {
            let s = UIView()
            s.isUserInteractionEnabled = false
            addSubview(s)
            seps.append(s)
        }
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ new: [Suggestion]) {
        guard new != items else { return }
        items = new
        for (i, b) in cells.enumerated() {
            let s = i < items.count ? items[i] : nil
            b.setTitle(s?.text, for: .normal)
            b.isEnabled = s != nil
            b.accessibilityLabel = s?.word
            b.isAccessibilityElement = s != nil
        }
        apply()
    }

    private func tap(_ i: Int) {
        guard i < items.count else { return }
        UIDevice.current.playInputClick()
        onPick?(items[i])
    }

    private func highlight(_ b: UIButton?, _ on: Bool) {
        b?.backgroundColor = on ? palette.key : .clear
    }

    private func apply() {
        for (i, b) in cells.enumerated() {
            // The typed word (in quotes) is secondary, like iOS.
            let typed = i == 0 && items.count > 1
            b.setTitleColor(typed ? palette.secondaryText : palette.text, for: .normal)
        }
        seps.forEach { $0.backgroundColor = palette.separator }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width / 3, h = bounds.height
        for (i, b) in cells.enumerated() {
            b.frame = CGRect(x: CGFloat(i) * w + 4, y: 4, width: w - 8, height: h - 8)
        }
        let px = 1 / max(1, traitCollection.displayScale)
        for (i, s) in seps.enumerated() {
            s.frame = CGRect(x: CGFloat(i + 1) * w - px / 2, y: (h - 24) / 2, width: px * 1.5, height: 24)
        }
    }
}
#endif
