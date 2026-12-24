#if DEBUG
import SwiftUI
import UIKit
import SilentHelpCore

/// Simulator check only.
/// - `-keyboardPreview [-keyboardText "<text>"] [-keyboardExpand YES] [-keyboardCheckInDue YES]
///   [-keyboardPage numbers|symbols]`
///   renders the keyboard's SwiftUI view in-app over a text buffer (same model,
///   scanner and policy as the extension; its own temp JokeTrend / JokePrefs).
/// - `-keyboardHost [-keyboardText "<text>"]` shows a focused, prefilled text
///   view so the real extension (when it is the active keyboard) scans it.
struct KeyboardPreviewView: View {
    @StateObject private var model: KeyboardModel
    @StateObject private var buffer: PreviewBuffer

    init() {
        let d = UserDefaults.standard
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyboard-preview")
        try? FileManager.default.removeItem(at: dir)
        let clock = PreviewClock()
        let trend = JokeTrend(store: dir.appendingPathComponent("trend.json"), now: { clock.now })
        if d.bool(forKey: "keyboardCheckInDue") {
            for day in (0..<5).reversed() {  // oldest first: record() prunes to the clock's last 7 days
                clock.now = Date().addingTimeInterval(-Double(day) * 86400)
                trend.record(subject: "self")
            }
            clock.now = Date()
        }
        let prefs = JokePrefs(defaults: UserDefaults(suiteName: "keyboard-preview")!)
        prefs.removeAll()
        let m = KeyboardModel(scanner: StripScanner(prefs: prefs, trend: trend))
        let b = PreviewBuffer(text: d.string(forKey: "keyboardText") ?? "")
        m.target = b
        _model = StateObject(wrappedValue: m)
        _buffer = StateObject(wrappedValue: b)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(buffer.text.isEmpty ? " " : buffer.text + "|")
                    .font(Theme.font(17))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.sidePadding)
            }
            KeyboardView(model: model)
                .frame(height: model.totalHeight)
        }
        .background(Theme.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            model.returnLabel = "send"
            switch UserDefaults.standard.string(forKey: "keyboardPage") {
            case "numbers": model.page = .numbers
            case "symbols": model.page = .symbols
            default: model.autoShift()
            }
            model.start()
            if UserDefaults.standard.bool(forKey: "keyboardExpand") {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    model.talk()
                }
            }
        }
    }
}

private final class PreviewClock: @unchecked Sendable { var now = Date() }

@MainActor
final class PreviewBuffer: ObservableObject, KeyboardTextTarget {
    @Published var text: String
    init(text: String) { self.text = text }
    var contextBefore: String? { text }
    var autocapitalizes: Bool { true }
    func insert(_ s: String) { text += s }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    func advanceInputMode() {}
}

/// A focused UITextView prefilled with `-keyboardText`, for the real extension.
struct KeyboardHostView: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.backgroundColor = .black
        v.textColor = .white
        v.font = .systemFont(ofSize: 18)
        v.returnKeyType = .send
        v.text = UserDefaults.standard.string(forKey: "keyboardText") ?? ""
        v.accessibilityIdentifier = "keyboardHost"
        if UserDefaults.standard.string(forKey: "keyboardScheme") == "light" {
            v.overrideUserInterfaceStyle = .light
            v.keyboardAppearance = .light
            v.backgroundColor = .white
            v.textColor = .black
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { v.becomeFirstResponder() }
        return v
    }
    func updateUIView(_ uiView: UITextView, context: Context) {}
}
#endif
