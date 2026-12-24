// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import SwiftUI
import UIKit
import SilentHelpCore

/// Colors that follow the system keyboard in light and dark.
struct KeyPalette {
    let dark: Bool
    var background: Color { dark ? Color(hex: 0x2B2B2D) : Color(hex: 0xD1D3D9) }
    var letterKey: Color { dark ? Color(hex: 0x6B6B6B) : .white }
    var modifierKey: Color { dark ? Color(hex: 0x464646) : Color(hex: 0xABB0BA) }
    var keyText: Color { dark ? .white : .black }
    var keyShadow: Color { dark ? Color.black.opacity(0.55) : Color(hex: 0x898A8D) }
    var secondaryText: Color { dark ? Color.white.opacity(0.6) : Color.black.opacity(0.55) }
    var separator: Color { dark ? Color.white.opacity(0.14) : Color.black.opacity(0.14) }
    /// iOS blue for the action return key; SilentHelp accent for the strip.
    var blue: Color { Color(red: 0, green: 122 / 255, blue: 1) }
    var blueText: Color { dark ? Color(red: 0.40, green: 0.69, blue: 1) : Color(red: 0, green: 0.40, blue: 0.88) }
    var stripButton: Color { dark ? Color(hex: 0x6B6B6B) : .white }

    /// UIKit equivalent of `background`, for the extension's own view.
    static var uiBackground: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x2B / 255, green: 0x2B / 255, blue: 0x2D / 255, alpha: 1)
                                                 : UIColor(red: 0xD1 / 255, green: 0xD3 / 255, blue: 0xD9 / 255, alpha: 1) }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Strip + QWERTY / 123 / #+= keys, styled like Apple's keyboard.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @Environment(\.colorScheme) private var scheme

    static let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }
    static let numberRows = [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                             ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
                             [".", ",", "?", "!", "'"]]
    static let symbolRows = [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                             ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
                             [".", ",", "?", "!", "'"]]

    private let spacing: CGFloat = 6
    private let rowSpacing: CGFloat = 11
    private let keyHeight: CGFloat = 42

    /// DEBUG preview only: `-keyboardScheme light|dark` (the preview screen forces dark).
    private var effectiveScheme: ColorScheme {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "keyboardScheme") {
        case "light": return .light
        case "dark": return .dark
        default: break
        }
        #endif
        return scheme
    }

    private var palette: KeyPalette { KeyPalette(dark: effectiveScheme == .dark) }

    var body: some View {
        let p = palette
        VStack(spacing: 0) {
            Strip(model: model, palette: p)
                .padding(.top, model.strip == .hidden ? 0 : 6)
            GeometryReader { geo in
                let unit = (geo.size.width - 6 - spacing * 9) / 10
                VStack(spacing: rowSpacing) {
                    rows(unit: unit, p: p)
                }
                .padding(.horizontal, 3)
                .padding(.top, 8)
            }
            .frame(height: KeyboardModel.keysHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(p.background)
        .environment(\.colorScheme, effectiveScheme)
    }

    private var current: [[String]] {
        switch model.page {
        case .letters: return Self.letterRows
        case .numbers: return Self.numberRows
        case .symbols: return Self.symbolRows
        }
    }

    private static let actionLabels: Set<String> = ["go", "search", "send", "join", "route", "continue"]

    @ViewBuilder
    private func rows(unit: CGFloat, p: KeyPalette) -> some View {
        let r = current
        HStack(spacing: spacing) {
            ForEach(Array(r[0].enumerated()), id: \.offset) { i, s in charKey(s, unit, p, edge: edge(i, r[0].count)) }
        }
        .zIndex(0)
        HStack(spacing: spacing) {
            ForEach(Array(r[1].enumerated()), id: \.offset) { i, s in charKey(s, unit, p, edge: edge(i, r[1].count)) }
        }
        .zIndex(1)
        HStack(spacing: spacing) {
            if model.page == .letters {
                KeyCap(width: unit * 1.3, height: keyHeight, style: .modifier, palette: p, action: model.tapShift) {
                    Image(systemName: shiftSymbol).font(.system(size: 18, weight: .regular))
                }
                .accessibilityLabel(model.shift == .locked ? "Caps lock" : "Shift")
                Spacer(minLength: 0)
                ForEach(Array(r[2].enumerated()), id: \.offset) { _, s in charKey(s, unit, p, edge: 0) }
                Spacer(minLength: 0)
            } else {
                KeyCap(width: unit * 1.3, height: keyHeight, style: .modifier, palette: p, action: model.symbolsToggle) {
                    Text(model.page == .symbols ? "123" : "#+=").font(.system(size: 16))
                }
                Spacer(minLength: 0)
                ForEach(Array(r[2].enumerated()), id: \.offset) { _, s in charKey(s, unit * 1.38, p, edge: 0) }
                Spacer(minLength: 0)
            }
            DeleteKey(width: unit * 1.3, height: keyHeight, model: model, palette: p)
        }
        .zIndex(2)
        HStack(spacing: spacing) {
            KeyCap(width: unit * 1.3, height: keyHeight, style: .modifier, palette: p, action: model.nextPage) {
                Text(model.page == .letters ? "123" : "ABC").font(.system(size: 16))
            }
            if model.showsGlobe {
                KeyCap(width: unit * 1.3, height: keyHeight, style: .modifier, palette: p, action: model.globe) {
                    Image(systemName: "globe").font(.system(size: 18))
                }
                .accessibilityLabel("Next keyboard")
            }
            KeyCap(width: nil, height: keyHeight, style: .letter, palette: p, action: { model.type(" ") }) {
                Text("space").font(.system(size: 16))
            }
            KeyCap(width: unit * 2.1, height: keyHeight,
                   style: Self.actionLabels.contains(model.returnLabel) ? .action : .modifier,
                   palette: p, action: { model.type("\n") }) {
                Text(model.returnLabel).font(.system(size: 16))
            }
        }
    }

    /// -1 first key of a row, +1 last, 0 otherwise (popup shifts inward).
    private func edge(_ i: Int, _ n: Int) -> Int { i == 0 ? -1 : (i == n - 1 ? 1 : 0) }

    private var shiftSymbol: String {
        switch model.shift {
        case .off: return "shift"
        case .on: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }

    private func charKey(_ s: String, _ w: CGFloat, _ p: KeyPalette, edge: Int) -> some View {
        let shown = model.page == .letters && model.shift != .off ? s.uppercased() : s
        return LetterKey(label: shown, width: w, height: keyHeight, palette: p, edge: edge) { model.type(s) }
    }
}

enum KeyStyle { case letter, modifier, action }

private func keyShape() -> RoundedRectangle { RoundedRectangle(cornerRadius: 5, style: .continuous) }

/// Key face with the system keyboard's 1 pt bottom shadow.
private struct KeyFace: ViewModifier {
    let fill: Color
    let shadow: Color
    func body(content: Content) -> some View {
        content
            .background(keyShape().fill(fill).shadow(color: shadow, radius: 0, x: 0, y: 1))
            .contentShape(keyShape())
    }
}

/// Modifier / space / return keys: plain button, press swaps the fill.
struct KeyCap<Label: View>: View {
    let width: CGFloat?
    let height: CGFloat
    let style: KeyStyle
    let palette: KeyPalette
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) { label() }
            .buttonStyle(KeyButtonStyle(style: style, palette: palette))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
    }
}

struct KeyButtonStyle: ButtonStyle {
    let style: KeyStyle
    let palette: KeyPalette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(style == .action ? Color.white : palette.keyText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(KeyFace(fill: fill(pressed: configuration.isPressed), shadow: palette.keyShadow))
    }

    private func fill(pressed: Bool) -> Color {
        switch style {
        case .letter: return pressed ? palette.modifierKey : palette.letterKey
        case .modifier: return pressed ? palette.letterKey : palette.modifierKey
        case .action: return pressed ? palette.blue.opacity(0.7) : palette.blue
        }
    }
}

/// Letter key: previews on touch-down (the iOS key bubble), types on touch-up inside the key.
struct LetterKey: View {
    let label: String
    let width: CGFloat
    let height: CGFloat
    let palette: KeyPalette
    let edge: Int
    let action: () -> Void
    @GestureState private var pressed = false

    var body: some View {
        Text(label)
            .font(.system(size: 25, weight: .regular))
            .foregroundStyle(palette.keyText)
            .frame(width: width, height: height)
            .modifier(KeyFace(fill: pressed ? palette.modifierKey : palette.letterKey, shadow: palette.keyShadow))
            .overlay(alignment: .bottom) {
                if pressed {
                    let bw = width * 1.55
                    KeyPopupShape(keyWidth: width, keyHeight: height, bubbleHeight: 52, edge: CGFloat(edge) * (bw - width) / 2)
                        .fill(palette.letterKey)
                        .shadow(color: palette.keyShadow.opacity(0.6), radius: 1.5, y: 1)
                        .frame(width: bw, height: height + 52)
                        .overlay(alignment: .top) {
                            Text(label)
                                .font(.system(size: 38, weight: .regular))
                                .foregroundStyle(palette.keyText)
                                .frame(height: 52)
                        }
                        .offset(x: CGFloat(edge) * (bw - width) / 2)
                        .allowsHitTesting(false)
                }
            }
            .zIndex(pressed ? 1 : 0)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressed) { _, state, _ in state = true }
                    .onEnded { v in
                        let r = CGRect(x: -6, y: -6, width: width + 12, height: height + 12)
                        if r.contains(v.location) { action() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// Bubble above a key joined to it by a short neck, like the iOS key preview.
/// `edge` is the horizontal shift of the bubble relative to the key.
struct KeyPopupShape: Shape {
    let keyWidth: CGFloat
    let keyHeight: CGFloat
    let bubbleHeight: CGFloat
    let edge: CGFloat

    func path(in rect: CGRect) -> Path {
        let bw = rect.width
        let kx = (bw - keyWidth) / 2 - edge
        let kr = kx + keyWidth
        let by = bubbleHeight
        let neck: CGFloat = 12
        let R: CGFloat = 10
        var p = Path()
        p.move(to: CGPoint(x: R, y: 0))
        p.addLine(to: CGPoint(x: bw - R, y: 0))
        p.addQuadCurve(to: CGPoint(x: bw, y: R), control: CGPoint(x: bw, y: 0))
        p.addLine(to: CGPoint(x: bw, y: by - R))
        p.addQuadCurve(to: CGPoint(x: kr, y: by + neck), control: CGPoint(x: bw, y: by))
        p.addLine(to: CGPoint(x: kr, y: by + keyHeight - 5))
        p.addQuadCurve(to: CGPoint(x: kr - 5, y: by + keyHeight), control: CGPoint(x: kr, y: by + keyHeight))
        p.addLine(to: CGPoint(x: kx + 5, y: by + keyHeight))
        p.addQuadCurve(to: CGPoint(x: kx, y: by + keyHeight - 5), control: CGPoint(x: kx, y: by + keyHeight))
        p.addLine(to: CGPoint(x: kx, y: by + neck))
        p.addQuadCurve(to: CGPoint(x: 0, y: by - R), control: CGPoint(x: 0, y: by))
        p.addLine(to: CGPoint(x: 0, y: R))
        p.addQuadCurve(to: CGPoint(x: R, y: 0), control: CGPoint(x: 0, y: 0))
        p.closeSubpath()
        return p
    }
}

/// Delete: one tap deletes once; holding repeats after 0.45 s every 80 ms.
/// The repeat lives in the model (stopped when the session ends) and the
/// pressed state is a @GestureState, so a cancelled gesture also stops it.
struct DeleteKey: View {
    let width: CGFloat
    let height: CGFloat
    @ObservedObject var model: KeyboardModel
    let palette: KeyPalette
    @GestureState private var pressed = false

    var body: some View {
        Image(systemName: pressed ? "delete.left.fill" : "delete.left")
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(palette.keyText)
            .frame(width: width, height: height)
            .modifier(KeyFace(fill: pressed ? palette.letterKey : palette.modifierKey, shadow: palette.keyShadow))
            .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
            .onChange(of: pressed) { _, down in
                if down { model.beginDelete() } else { model.endDelete() }
            }
            .onDisappear { model.endDelete() }
            .accessibilityLabel("Delete")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.delete() }
    }
}

/// Runs `action` now, then repeatedly while held, at most `maxRepeats` times
/// per hold. Cancelled on stop() and on deinit.
@MainActor
final class Repeater {
    static let maxRepeats = 200
    private var task: Task<Void, Never>?

    func start(_ action: @escaping @MainActor () -> Void) {
        stop()
        action()
        task = Task {
            try? await Task.sleep(for: .milliseconds(450))
            var n = 1
            while !Task.isCancelled && n < Self.maxRepeats {
                action()
                n += 1
                try? await Task.sleep(for: .milliseconds(80))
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
