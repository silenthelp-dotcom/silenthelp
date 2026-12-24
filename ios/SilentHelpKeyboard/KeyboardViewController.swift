import UIKit
import SwiftUI
import Combine
import SilentHelpCore

/// SilentHelp keyboard. No Full Access, no network: the detector runs in this
/// process on what is before the cursor, and nothing typed is stored or sent.
final class KeyboardViewController: UIInputViewController, KeyboardTextTarget {
    private let model = KeyboardModel.live()
    private var host: UIHostingController<KeyboardView>?
    private var height: NSLayoutConstraint?
    private var subs = Set<AnyCancellable>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = KeyPalette.uiBackground
        model.target = self

        let h = view.heightAnchor.constraint(equalToConstant: model.totalHeight)
        h.priority = .defaultHigh
        h.isActive = true
        height = h
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateHeight() }
            .store(in: &subs)

        KeyboardMemory.log("launch")
        model.start()  // warms the detector off the main thread
    }

    /// The system keeps a finished session's input view (`self.view`) alive
    /// after this controller is gone; a hosting view left inside it kept the
    /// SwiftUI graph and model alive too (~2 MB per session, measured). So the
    /// host is detached on disappear and on deinit.
    private func installHost() {
        guard host == nil else { return }
        let host = UIHostingController(rootView: KeyboardView(model: model))
        host.view.backgroundColor = KeyPalette.uiBackground
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.host = host
        applyAppearance()
    }

    private func removeHost() {
        guard let host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.endSession()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        removeHost()
        KeyboardMemory.log("disappear")
    }

    isolated deinit {
        model.endSession()
        removeHost()
        KeyboardMemory.relieve()
        KeyboardMemory.log("deinit")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        installHost()
        refreshTraits()
        model.autoShift()
        model.scanNow()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let globe = needsInputModeSwitchKey
        if model.showsGlobe != globe { model.showsGlobe = globe }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        refreshTraits()
        model.contextChanged()
    }

    private func updateHeight() {
        guard let height, height.constant != model.totalHeight else { return }
        height.constant = model.totalHeight
    }

    /// Follow the host field's keyboard appearance; otherwise the system setting.
    private func applyAppearance() {
        let style: UIUserInterfaceStyle
        switch textDocumentProxy.keyboardAppearance ?? .default {
        case .dark: style = .dark
        case .light: style = .light
        default: style = .unspecified
        }
        view.overrideUserInterfaceStyle = style
        host?.overrideUserInterfaceStyle = style
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyAppearance()
    }

    private func refreshTraits() {
        applyAppearance()
        model.returnLabel = Self.label(for: textDocumentProxy.returnKeyType ?? .default)
    }

    static func label(for t: UIReturnKeyType) -> String {
        switch t {
        case .go: return "go"
        case .google, .yahoo, .search: return "search"
        case .join: return "join"
        case .next: return "next"
        case .route: return "route"
        case .send: return "send"
        case .done: return "done"
        case .emergencyCall: return "call"
        case .continue: return "continue"
        default: return "return"
        }
    }

    // MARK: KeyboardTextTarget

    var contextBefore: String? { textDocumentProxy.documentContextBeforeInput }
    var autocapitalizes: Bool { (textDocumentProxy.autocapitalizationType ?? .sentences) != .none }
    func insert(_ text: String) { textDocumentProxy.insertText(text) }
    func deleteBackward() { textDocumentProxy.deleteBackward() }
    func advanceInputMode() { advanceToNextInputMode() }
}
