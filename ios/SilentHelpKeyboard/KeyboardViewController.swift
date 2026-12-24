import UIKit
import SilentHelpCore

/// The input view: transparent (the system's keyboard panel shows through)
/// and an enabling view for the standard keyboard click.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// SilentHelp keyboard. No Full Access, no network: the detector runs in this
/// process on what is before the cursor, and nothing typed is stored or sent.
final class KeyboardViewController: UIInputViewController, KeyboardTextTarget {
    private let model = KeyboardModel.live()
    private var root: KeyboardRootView?
    private var height: NSLayoutConstraint?

    override func loadView() {
        let v = KeyboardInputView(frame: .zero, inputViewStyle: .default)
        v.backgroundColor = .clear
        v.clipsToBounds = false
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.target = self
        if view.bounds.width > 0 { model.metrics.width = view.bounds.width }
        let h = view.heightAnchor.constraint(equalToConstant: model.totalHeight)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        height = h
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyAppearance()
        }
        KeyboardMemory.log("launch")
        model.start()  // warms the detector off the main thread
    }

    /// The system keeps a finished session's input view (`self.view`) alive
    /// after this controller is gone, so the keys view (which points at the
    /// model) is detached on disappear and on deinit.
    private func installRoot() {
        guard root == nil else { return }
        let r = KeyboardRootView(model: model)
        r.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(r)
        NSLayoutConstraint.activate([
            r.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            r.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            r.topAnchor.constraint(equalTo: view.topAnchor),
            r.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        r.onHeightChange = { [weak self] in self?.updateHeight() }
        root = r
        applyAppearance()
    }

    private func removeRoot() {
        root?.keysView.cancelAll()
        root?.removeFromSuperview()
        root = nil
        model.onKeys = nil
        model.onStrip = nil
        model.onSuggestions = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.endSession()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        removeRoot()
        KeyboardMemory.log("disappear")
    }

    isolated deinit {
        model.endSession()
        removeRoot()
        KeyboardMemory.relieve()
        KeyboardMemory.log("deinit")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        installRoot()
        refreshTraits()
        model.autoShift()
        model.scheduleSuggestions()
        model.scanNow()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        model.showsGlobe = needsInputModeSwitchKey
        updateHeight()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        refreshTraits()
        model.autoShift()
        model.scheduleSuggestions()
        model.contextChanged()
    }

    private func updateHeight() {
        guard let height else { return }
        let h = model.totalHeight
        if height.constant != h { height.constant = h }
    }

    /// Follow the host field's keyboard appearance; otherwise the system setting.
    private func applyAppearance() {
        let dark: Bool
        switch textDocumentProxy.keyboardAppearance ?? .default {
        case .dark: dark = true
        case .light: dark = false
        default: dark = traitCollection.userInterfaceStyle == .dark
        }
        if root?.palette.dark != dark { root?.palette = KeyPalette(dark: dark) }
    }

    private func refreshTraits() {
        applyAppearance()
        let proxy = textDocumentProxy
        model.returnKey = ReturnKey(proxy.returnKeyType ?? .default)
        let type = proxy.keyboardType ?? .default
        let kind: KeyboardKind
        switch type {
        case .emailAddress: kind = .email
        case .URL: kind = .url
        case .numberPad, .asciiCapableNumberPad, .phonePad: kind = .numberPad
        case .decimalPad: kind = .decimalPad
        default: kind = .text
        }
        if kind != model.kind {
            model.kind = kind
            if type == .numbersAndPunctuation { model.page = .numbers }
        }
        model.suggestionsEnabled = proxy.autocorrectionType != .no && proxy.spellCheckingType != .no
        model.language = Speller.language(textInputMode?.primaryLanguage)
    }

    // MARK: KeyboardTextTarget

    var contextBefore: String? { textDocumentProxy.documentContextBeforeInput }
    var autocapitalizes: Bool { autocapMode != .none }
    var autocapMode: AutocapMode {
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .none: return .none
        case .words: return .words
        case .allCharacters: return .allCharacters
        default: return .sentences
        }
    }
    func insert(_ text: String) { textDocumentProxy.insertText(text) }
    func deleteBackward() { textDocumentProxy.deleteBackward() }
    func advanceInputMode() { advanceToNextInputMode() }
    func moveCursor(by offset: Int) { textDocumentProxy.adjustTextPosition(byCharacterOffset: offset) }
}
