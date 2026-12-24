import SwiftUI
import SilentHelpCore

/// Strip + QWERTY / 123 / #+= keys. Black + #007aff, glass keys.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    static let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }
    static let numberRows = [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                             ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
                             [".", ",", "?", "!", "'"]]
    static let symbolRows = [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                             ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
                             [".", ",", "?", "!", "'"]]

    private let spacing: CGFloat = 6
    private let rowSpacing: CGFloat = 11
    private let keyHeight: CGFloat = 43

    var body: some View {
        VStack(spacing: 0) {
            Strip(model: model)
                .padding(.horizontal, 6)
                .padding(.top, model.strip == .hidden ? 0 : 6)
            GeometryReader { geo in
                let unit = (geo.size.width - 6 - spacing * 9) / 10
                VStack(spacing: rowSpacing) {
                    rows(unit: unit)
                }
                .padding(.horizontal, 3)
                .padding(.top, 8)
            }
            .frame(height: KeyboardModel.keysHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Theme.black)
    }

    private var current: [[String]] {
        switch model.page {
        case .letters: return Self.letterRows
        case .numbers: return Self.numberRows
        case .symbols: return Self.symbolRows
        }
    }

    @ViewBuilder
    private func rows(unit: CGFloat) -> some View {
        let r = current
        HStack(spacing: spacing) { ForEach(r[0], id: \.self) { charKey($0, unit) } }
        HStack(spacing: spacing) { ForEach(r[1], id: \.self) { charKey($0, unit) } }
        HStack(spacing: spacing) {
            if model.page == .letters {
                KeyCap(width: unit * 1.35, height: keyHeight, style: .function, action: model.tapShift) {
                    Image(systemName: shiftSymbol).font(.system(size: 18, weight: .medium))
                }
                .accessibilityLabel(model.shift == .locked ? "Caps lock" : "Shift")
                Spacer(minLength: 0)
                ForEach(r[2], id: \.self) { charKey($0, unit) }
                Spacer(minLength: 0)
            } else {
                KeyCap(width: unit * 1.35, height: keyHeight, style: .function, action: model.symbolsToggle) {
                    Text(model.page == .symbols ? "123" : "#+=").font(Theme.font(15))
                }
                Spacer(minLength: 0)
                ForEach(r[2], id: \.self) { charKey($0, unit * 1.38) }
                Spacer(minLength: 0)
            }
            DeleteKey(width: unit * 1.35, height: keyHeight, action: model.delete)
        }
        HStack(spacing: spacing) {
            KeyCap(width: unit * 1.35, height: keyHeight, style: .function, action: model.nextPage) {
                Text(model.page == .letters ? "123" : "ABC").font(Theme.font(15))
            }
            if model.showsGlobe {
                KeyCap(width: unit * 1.1, height: keyHeight, style: .function, action: model.globe) {
                    Image(systemName: "globe").font(.system(size: 18))
                }
                .accessibilityLabel("Next keyboard")
            }
            KeyCap(width: nil, height: keyHeight, style: .character, action: { model.type(" ") }) {
                Text("space").font(Theme.font(15))
            }
            KeyCap(width: unit * 2.3, height: keyHeight, style: .primary, action: { model.type("\n") }) {
                Text(model.returnLabel).font(Theme.font(15, weight: .medium))
            }
        }
    }

    private var shiftSymbol: String {
        switch model.shift {
        case .off: return "shift"
        case .on: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }

    private func charKey(_ s: String, _ w: CGFloat) -> some View {
        let shown = model.page == .letters && model.shift != .off ? s.uppercased() : s
        return KeyCap(width: w, height: keyHeight, style: .character, action: { model.type(s) }) {
            Text(shown).font(Theme.font(model.page == .letters ? 22 : 20))
        }
        .accessibilityLabel(shown)
    }
}

enum KeyStyle { case character, function, primary }

struct KeyCap<Label: View>: View {
    let width: CGFloat?
    let height: CGFloat
    let style: KeyStyle
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) { label() }
            .buttonStyle(KeyButtonStyle(style: style))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
    }
}

struct KeyButtonStyle: ButtonStyle {
    let style: KeyStyle

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(fill(pressed: configuration.isPressed)))
            .overlay(shape.strokeBorder(Color.white.opacity(style == .primary ? 0 : 0.10), lineWidth: 0.8))
            .contentShape(shape)
    }

    private func fill(pressed: Bool) -> Color {
        switch style {
        case .primary: return pressed ? Theme.blue.opacity(0.7) : Theme.blue
        case .character: return Color.white.opacity(pressed ? 0.30 : 0.17)
        case .function: return Color.white.opacity(pressed ? 0.24 : 0.09)
        }
    }
}

/// Delete: one tap deletes once; holding repeats after 0.45 s every 80 ms.
struct DeleteKey: View {
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    @StateObject private var repeater = Repeater()
    @State private var pressed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Image(systemName: pressed ? "delete.left.fill" : "delete.left")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .background(shape.fill(Color.white.opacity(pressed ? 0.24 : 0.09)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        repeater.start(action)
                    }
                    .onEnded { _ in
                        pressed = false
                        repeater.stop()
                    }
            )
            .accessibilityLabel("Delete")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

@MainActor
final class Repeater: ObservableObject {
    private var task: Task<Void, Never>?

    func start(_ action: @escaping () -> Void) {
        task?.cancel()
        action()
        task = Task {
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
