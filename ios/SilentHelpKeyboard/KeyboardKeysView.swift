// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import UIKit

/// All keys in one view: drawn with Core Graphics, touches handled directly
/// (no gesture recognizers, no SwiftUI), so a keystroke costs one redraw.
///
/// Like iOS: a key's touch target fills the gaps around it; a character key
/// shows its preview on touch-down and types on touch-up (or as soon as the
/// next finger lands, so fast rolling taps keep their order); delete acts on
/// touch-down and repeats; holding the space bar moves the cursor.
@MainActor
final class KeyboardKeysView: UIView {
    weak var model: KeyboardModel?
    /// Where key previews are added, so they can rise above this view (over the bar).
    weak var popupHost: UIView?

    var palette = KeyPalette(dark: true) {
        didSet { setNeedsDisplay(); popups.values.forEach { $0.palette = palette } }
    }
    var metrics = KeyboardMetrics(width: 430) { didSet { if metrics != oldValue { reload() } } }

    private(set) var keys: [KeyCap] = []
    private var layoutKey: (KeyPage, KeyboardKind, Bool, CGFloat)?
    private var pressed: Set<Int> = []

    private struct TouchState {
        var key: Int?            // index into `keys`, nil when over nothing
        var kind: KeyKind
        var committed = false    // character already typed (rolling tap)
        var pageSwitch: KeyPage? // page to return to when this touch slid onto a key
        var start: CGPoint
        var trackpad = false
        var lastX: CGFloat
        var hold: Timer?
    }
    private var touchesState: [ObjectIdentifier: TouchState] = [:]
    private var popups: [ObjectIdentifier: KeyPopupView] = [:]
    private var spare: [KeyPopupView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        contentMode = .redraw
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Rebuilds the key frames when the page / field type / width changed,
    /// and redraws (shift and the return key only need the redraw).
    func reload() {
        guard let model else { return }
        let k = (model.page, model.kind, model.showsGlobe, metrics.width)
        if layoutKey == nil || layoutKey! != k {
            layoutKey = k
            keys = KeyboardLayout.keys(page: model.page, kind: model.kind, globe: model.showsGlobe, m: metrics)
            pressed.removeAll()
            // Touches still down point at the old layout.
            for id in touchesState.keys {
                touchesState[id]?.key = nil
                if touchesState[id]?.pageSwitch == nil { touchesState[id]?.committed = true }
                hidePopup(id)
            }
        }
        axCache = nil
        setNeedsDisplay()
    }

    // MARK: drawing

    private static var fontCache: [CGFloat: UIFont] = [:]
    private static func font(_ size: CGFloat) -> UIFont {
        if let f = fontCache[size] { return f }
        let f = UIFont.systemFont(ofSize: size, weight: .regular)
        fontCache[size] = f
        return f
    }

    private var iconCache: [String: UIImage] = [:]
    private func icon(_ name: String, _ color: UIColor, size: CGFloat = 19, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        let key = "\(name)|\(size)|\(color.description)"
        if let i = iconCache[key] { return i }
        let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        let i = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(color, renderingMode: .alwaysOriginal)
        iconCache[key] = i
        return i
    }

    func label(for kind: KeyKind) -> String {
        guard let model else { return "" }
        switch kind {
        case .char(let s):
            return model.page == .letters && model.kind != .url && model.shift != .off ? s.uppercased() : s
        case .pageToggle: return model.page == .letters ? "123" : "ABC"
        case .symbolsToggle: return model.page == .symbols ? "123" : "#+="
        case .ret:
            if case .word(let w, _) = model.returnKey { return w }
            return ""
        default: return ""
        }
    }

    override func draw(_ rect: CGRect) {
        guard let model else { return }
        let p = palette
        for (i, k) in keys.enumerated() where k.frame.intersects(rect) {
            if k.kind == .empty { continue }
            let down = pressed.contains(i)
            let fill: UIColor
            switch k.kind {
            case .ret where model.returnKey.isAction: fill = down ? p.bluePressed : p.blue
            case .char, .space: fill = down && k.kind == .space ? p.keyPressed : p.key
            default: fill = down ? p.modifierPressed : p.modifier
            }
            fill.setFill()
            UIBezierPath(roundedRect: k.frame, cornerRadius: metrics.cornerRadius).fill()

            let textColor = k.kind == .ret && model.returnKey.isAction ? UIColor.white : p.text
            switch k.kind {
            case .char(let s):
                let size: CGFloat = s.count > 1 ? 18 : (metrics.landscape ? 21 : 23)
                drawText(label(for: k.kind), in: k.frame, size: size, color: textColor, letter: true)
            case .pageToggle, .symbolsToggle:
                drawText(label(for: k.kind), in: k.frame, size: 17, color: textColor, letter: false)
            case .ret:
                switch model.returnKey {
                case .return: drawIcon(icon("return.left", textColor), in: k.frame)
                case .send: drawIcon(icon("arrow.up", textColor, size: 20, weight: .medium), in: k.frame)
                case .word(let w, _): drawText(w, in: k.frame, size: 17, color: textColor, letter: false)
                }
            case .shift:
                let name: String
                switch model.shift {
                case .off: name = "shift"
                case .on: name = "shift.fill"
                case .locked: name = "capslock.fill"
                }
                drawIcon(icon(name, textColor, size: 19, weight: .medium), in: k.frame)
            case .delete:
                drawIcon(icon(down ? "delete.left.fill" : "delete.left", textColor, size: 19), in: k.frame)
            case .globe:
                drawIcon(icon("globe", textColor, size: 19), in: k.frame)
            case .space, .empty:
                break
            }
        }
    }

    private func drawText(_ s: String, in f: CGRect, size: CGFloat, color: UIColor, letter: Bool) {
        let font = Self.font(size)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = s as NSString
        let sz = str.size(withAttributes: attrs)
        // Lowercase letters sit a touch lower than capitals on Apple's keys.
        let nudge: CGFloat = letter ? -1 : 0
        str.draw(at: CGPoint(x: f.midX - sz.width / 2, y: f.midY - sz.height / 2 + nudge), withAttributes: attrs)
    }

    private func drawIcon(_ img: UIImage?, in f: CGRect) {
        guard let img else { return }
        img.draw(at: CGPoint(x: f.midX - img.size.width / 2, y: f.midY - img.size.height / 2))
    }

    private func redraw(_ i: Int) {
        guard keys.indices.contains(i) else { return }
        setNeedsDisplay(keys[i].frame.insetBy(dx: -2, dy: -2))
    }

    private func setPressed(_ i: Int?, _ on: Bool) {
        guard let i else { return }
        if on { pressed.insert(i) } else { pressed.remove(i) }
        redraw(i)
    }

    // MARK: touches

    func keyIndex(at p: CGPoint) -> Int? {
        keys.firstIndex { $0.kind != .empty && $0.hit.contains(p) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let model else { return }
        for t in touches {
            let p = t.location(in: self)
            guard let i = keyIndex(at: p) else { continue }
            let kind = keys[i].kind
            let id = ObjectIdentifier(t)

            // A new finger commits the character keys still held (rolling taps keep their order).
            for (other, st) in touchesState where !st.committed {
                if case .char = st.kind, let k = st.key {
                    commit(k)
                    touchesState[other]?.committed = true
                    setPressed(k, false)
                    hidePopup(other)
                }
            }

            UIDevice.current.playInputClick()
            var st = TouchState(key: i, kind: kind, start: p, lastX: p.x)
            switch kind {
            case .char:
                setPressed(i, true)
                showPopup(id, key: i)
            case .delete:
                setPressed(i, true)
                model.beginDelete()
            case .shift:
                model.tapShift()
            case .pageToggle, .symbolsToggle:
                st.pageSwitch = model.page
                st.key = nil
                if kind == .pageToggle { model.nextPage() } else { model.symbolsToggle() }
            case .space:
                setPressed(i, true)
                st.hold = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.touchesState[id]?.trackpad = true }
                }
            case .ret, .globe:
                setPressed(i, true)
            case .empty:
                continue
            }
            touchesState[id] = st
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let model else { return }
        for t in touches {
            let id = ObjectIdentifier(t)
            guard var st = touchesState[id], !st.committed else { continue }
            let p = t.location(in: self)
            switch st.kind {
            case .space where st.trackpad:
                let step: CGFloat = 8
                let n = Int((p.x - st.lastX) / step)
                if n != 0 {
                    model.moveCursor(by: n)
                    st.lastX += CGFloat(n) * step
                }
            case .char:
                // Slide to a neighbouring character key, like iOS.
                if let i = keyIndex(at: p), i != st.key, case .char = keys[i].kind {
                    setPressed(st.key, false)
                    st.key = i
                    setPressed(i, true)
                    showPopup(id, key: i)
                }
            case .pageToggle, .symbolsToggle:
                // Hold 123, slide onto a key, release: types it and returns.
                guard hypot(p.x - st.start.x, p.y - st.start.y) > 12 else { break }
                let i = keyIndex(at: p)
                if i != st.key {
                    setPressed(st.key, false)
                    hidePopup(id)
                    st.key = nil
                    if let i, case .char = keys[i].kind {
                        st.key = i
                        setPressed(i, true)
                        showPopup(id, key: i)
                    }
                }
            default:
                break
            }
            touchesState[id] = st
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let model else { return }
        for t in touches {
            let id = ObjectIdentifier(t)
            guard let st = touchesState.removeValue(forKey: id) else { continue }
            st.hold?.invalidate()
            hidePopup(id)
            setPressed(st.key, false)
            switch st.kind {
            case .char:
                if !st.committed, let k = st.key { commit(k) }
            case .delete:
                model.endDelete()
            case .space:
                if !st.trackpad, !st.committed { model.typeKey(.space) }
            case .ret:
                if !st.committed { model.typeKey(.ret) }
            case .globe:
                if !st.committed { model.globe() }
            case .pageToggle, .symbolsToggle:
                if let k = st.key, keys.indices.contains(k), case .char = keys[k].kind, let back = st.pageSwitch {
                    commit(k)
                    model.page = back
                }
            default:
                break
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let id = ObjectIdentifier(t)
            guard let st = touchesState.removeValue(forKey: id) else { continue }
            st.hold?.invalidate()
            hidePopup(id)
            setPressed(st.key, false)
            if st.kind == .delete { model?.endDelete() }
        }
    }

    /// Session over: drop every touch without typing.
    func cancelAll() {
        for (id, st) in touchesState {
            st.hold?.invalidate()
            hidePopup(id)
        }
        touchesState.removeAll()
        pressed.removeAll()
        setNeedsDisplay()
    }

    private func commit(_ i: Int) {
        guard keys.indices.contains(i) else { return }
        model?.typeKey(keys[i].kind)
    }

    // MARK: key preview

    private func showPopup(_ id: ObjectIdentifier, key i: Int) {
        guard let host = popupHost, keys.indices.contains(i) else { return }
        let pop = popups[id] ?? (spare.popLast() ?? KeyPopupView())
        popups[id] = pop
        pop.palette = palette
        if pop.superview !== host { host.addSubview(pop) }
        let f = convert(keys[i].frame, to: host)
        pop.show(label: label(for: keys[i].kind), keyFrame: f, in: host.bounds, landscape: metrics.landscape)
    }

    private func hidePopup(_ id: ObjectIdentifier) {
        guard let pop = popups.removeValue(forKey: id) else { return }
        pop.isHidden = true
        spare.append(pop)
    }

    // MARK: accessibility (VoiceOver, UI tests)

    private var axCache: [UIAccessibilityElement]?

    override var accessibilityElements: [Any]? {
        get {
            if let axCache { return axCache }
            let els = keys.enumerated().compactMap { i, k -> UIAccessibilityElement? in
                guard k.kind != .empty else { return nil }
                let e = KeyElement(accessibilityContainer: self)
                e.accessibilityFrameInContainerSpace = k.frame
                e.accessibilityTraits = .keyboardKey
                e.accessibilityLabel = axLabel(k.kind)
                e.activate = { [weak self] in self?.activate(i) }
                return e
            }
            axCache = els
            return els
        }
        set {}
    }

    private func axLabel(_ kind: KeyKind) -> String {
        switch kind {
        case .char: return label(for: kind)
        case .shift: return model?.shift == .locked ? "caps lock" : "shift"
        case .delete: return "delete"
        case .space: return "space"
        case .globe: return "next keyboard"
        case .ret:
            switch model?.returnKey ?? .return {
            case .return: return "return"
            case .send: return "send"
            case .word(let w, _): return w
            }
        case .pageToggle: return model?.page == .letters ? "more, numbers" : "more, letters"
        case .symbolsToggle: return model?.page == .symbols ? "more, numbers" : "more, symbols"
        case .empty: return ""
        }
    }

    private func activate(_ i: Int) {
        guard let model, keys.indices.contains(i) else { return }
        switch keys[i].kind {
        case .char, .space, .ret: model.typeKey(keys[i].kind)
        case .delete: model.delete()
        case .shift: model.tapShift()
        case .pageToggle: model.nextPage()
        case .symbolsToggle: model.symbolsToggle()
        case .globe: model.globe()
        case .empty: break
        }
    }
}

private final class KeyElement: UIAccessibilityElement {
    var activate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        activate?()
        return true
    }
}

/// The iOS key preview: a bubble above the key joined to it by a neck.
@MainActor
final class KeyPopupView: UIView {
    var palette = KeyPalette(dark: true) {
        didSet {
            shape.fillColor = palette.popup.cgColor
            shape.shadowColor = palette.popupShadow.cgColor
            label.textColor = palette.text
        }
    }
    private let shape = CAShapeLayer()
    private let label = UILabel()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        shape.shadowOpacity = 1
        shape.shadowRadius = 2
        shape.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(shape)
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(label text: String, keyFrame k: CGRect, in bounds: CGRect, landscape: Bool) {
        let grow: CGFloat = landscape ? 8 : 12
        let bw = k.width + 2 * grow
        let bh: CGFloat = landscape ? 40 : 52
        var bx = k.midX - bw / 2
        bx = min(max(bx, bounds.minX + 1), bounds.maxX - bw - 1)
        // Stay inside the input view: the system clips anything above it.
        let top = max(k.minY - bh, bounds.minY)
        let frame = CGRect(x: bx, y: top, width: bw, height: k.maxY - top)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.frame = frame
        let path = Self.path(bubble: CGSize(width: bw, height: k.minY - top), keyX: k.minX - bx, keyWidth: k.width, keyHeight: k.height)
        shape.path = path
        shape.shadowPath = path
        CATransaction.commit()
        let room = k.minY - top
        label.font = .systemFont(ofSize: text.count > 1 ? 22 : min(36, max(26, room - 6)), weight: .regular)
        label.text = text
        label.frame = CGRect(x: 0, y: 0, width: bw, height: k.minY - top)
        isHidden = false
    }

    static func path(bubble: CGSize, keyX kx: CGFloat, keyWidth kw: CGFloat, keyHeight kh: CGFloat) -> CGPath {
        let bw = bubble.width, by = bubble.height
        let kr = kx + kw
        let R: CGFloat = 10, neck: CGFloat = min(12, kh / 3), r: CGFloat = 7
        let p = UIBezierPath()
        p.move(to: CGPoint(x: R, y: 0))
        p.addLine(to: CGPoint(x: bw - R, y: 0))
        p.addQuadCurve(to: CGPoint(x: bw, y: R), controlPoint: CGPoint(x: bw, y: 0))
        p.addLine(to: CGPoint(x: bw, y: by - R))
        p.addQuadCurve(to: CGPoint(x: kr, y: by + neck), controlPoint: CGPoint(x: kr, y: by))
        p.addLine(to: CGPoint(x: kr, y: by + kh - r))
        p.addQuadCurve(to: CGPoint(x: kr - r, y: by + kh), controlPoint: CGPoint(x: kr, y: by + kh))
        p.addLine(to: CGPoint(x: kx + r, y: by + kh))
        p.addQuadCurve(to: CGPoint(x: kx, y: by + kh - r), controlPoint: CGPoint(x: kx, y: by + kh))
        p.addLine(to: CGPoint(x: kx, y: by + neck))
        p.addQuadCurve(to: CGPoint(x: 0, y: by - R), controlPoint: CGPoint(x: kx, y: by))
        p.addLine(to: CGPoint(x: 0, y: R))
        p.addQuadCurve(to: CGPoint(x: R, y: 0), controlPoint: CGPoint(x: 0, y: 0))
        p.close()
        return p.cgPath
    }
}
#endif
