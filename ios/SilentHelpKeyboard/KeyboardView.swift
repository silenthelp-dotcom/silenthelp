// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import SwiftUI
import UIKit
import SilentHelpCore

/// The whole keyboard in UIKit: the bar row (suggestions, or the SilentHelp
/// strip, or its expanded help) above the keys. Transparent, so the system's
/// keyboard panel (iOS 26 glass) shows through like behind Apple's keyboard.
@MainActor
final class KeyboardRootView: UIView {
    private weak var model: KeyboardModel?
    let keysView = KeyboardKeysView()
    private let bar = SuggestionBar()
    private let strip = StripView()
    private let expandedView = ExpandedHelpView()
    private let panel = CAShapeLayer()
    /// Height changed (strip expanded / collapsed, width changed).
    var onHeightChange: (() -> Void)?
    /// In-app DEBUG preview only: draws a stand-in for the system panel.
    var drawsPreviewPanel = false { didSet { panel.isHidden = !drawsPreviewPanel; setNeedsLayout() } }

    var palette = KeyPalette(dark: true) {
        didSet {
            keysView.palette = palette
            bar.palette = palette
            strip.palette = palette
            expandedView.palette = palette
            panel.fillColor = palette.previewPanel.cgColor
        }
    }

    init(model: KeyboardModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false
        panel.isHidden = true
        layer.addSublayer(panel)
        keysView.model = model
        keysView.popupHost = self
        [bar, strip, expandedView, keysView].forEach(addSubview)
        bar.onPick = { [weak model] s in model?.pick(s) }
        strip.onJoking = { [weak model] in model?.joking() }
        strip.onTalk = { [weak model] in model?.talk() }
        expandedView.onClose = { [weak model] in model?.collapse() }
        model.onKeys = { [weak self] in self?.keysView.reload() }
        model.onSuggestions = { [weak self, weak model] in self?.bar.set(model?.suggestions ?? []) }
        model.onStrip = { [weak self] in self?.stripChanged() }
        keysView.reload()
        stripChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var preferredHeight: CGFloat { model?.totalHeight ?? 0 }

    private func stripChanged() {
        guard let model else { return }
        let message = model.strip.message
        if let message { strip.set(message) }
        let showStrip = message != nil && !model.expanded
        let showExpanded = message != nil && model.expanded
        bar.isHidden = message != nil
        strip.isHidden = !showStrip
        expandedView.isHidden = !showExpanded
        setNeedsLayout()
        onHeightChange?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model else { return }
        let w = bounds.width
        if w > 0, model.metrics.width != w {
            model.metrics.width = w
            keysView.metrics = model.metrics
            onHeightChange?()
        }
        let m = model.metrics
        let top = model.strip != .hidden && model.expanded ? m.expandedHeight : m.barHeight
        bar.frame = CGRect(x: 0, y: 0, width: w, height: m.barHeight)
        strip.frame = bar.frame
        expandedView.frame = CGRect(x: 0, y: 0, width: w, height: m.expandedHeight)
        keysView.frame = CGRect(x: 0, y: top, width: w, height: m.keysHeight)
        if drawsPreviewPanel {
            panel.path = UIBezierPath(roundedRect: bounds, byRoundingCorners: [.topLeft, .topRight],
                                      cornerRadii: CGSize(width: 28, height: 28)).cgPath
        }
    }

    /// Key previews may rise above the keys view (over the bar row).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point)
    }
}

/// SwiftUI wrapper for the app's DEBUG -keyboardPreview screen.
struct KeyboardView: UIViewRepresentable {
    @ObservedObject var model: KeyboardModel

    func makeUIView(context: Context) -> KeyboardRootView {
        let v = KeyboardRootView(model: model)
        v.drawsPreviewPanel = true
        var dark = true
        #if DEBUG
        if UserDefaults.standard.string(forKey: "keyboardScheme") == "light" { dark = false }
        #endif
        v.palette = KeyPalette(dark: dark)
        v.onHeightChange = { [weak model] in DispatchQueue.main.async { model?.objectWillChange.send() } }
        model.scheduleSuggestions()
        return v
    }

    func updateUIView(_ v: KeyboardRootView, context: Context) {
        v.keysView.reload()
    }
}

/// Runs `action(n)` now (n = 0), then repeatedly while held, at most
/// `maxRepeats` times per hold. Cancelled on stop() and on deinit.
@MainActor
final class Repeater {
    static let maxRepeats = 200
    private var task: Task<Void, Never>?

    func start(_ action: @escaping @MainActor (Int) -> Void) {
        stop()
        action(0)
        task = Task {
            try? await Task.sleep(for: .milliseconds(450))
            var n = 1
            while !Task.isCancelled && n < Self.maxRepeats {
                action(n)
                n += 1
                // Characters first, then whole words, slower (like iOS).
                try? await Task.sleep(for: .milliseconds(n > KeyboardModel.wordDeleteAfter ? 220 : 90))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    isolated deinit { task?.cancel() }
}
#endif
