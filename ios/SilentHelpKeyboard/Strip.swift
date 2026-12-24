// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import SwiftUI
import SilentHelpCore

/// The strip above the keys. Never takes focus or blocks typing; a keyboard
/// without Full Access cannot open URLs, so "Talk to SilentHelp" expands help
/// lines in place as plain text.
struct Strip: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        Group {
            if let message = model.strip.message {
                if model.expanded { expandedPanel } else { prompt(message) }
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.strip)
        .animation(.easeOut(duration: 0.18), value: model.expanded)
    }

    private var tint: Color? { model.strip == .askBeforeSend ? Theme.blue : nil }

    private func prompt(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(message)
                .font(Theme.font(15, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(spacing: 8) {
                StripButton(title: "I'm joking", action: model.joking)
                StripButton(title: "Talk to SilentHelp", tint: Theme.blue, action: model.talk)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: tint)
        .accessibilityElement(children: .contain)
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("You don't have to handle this alone.")
                    .font(Theme.font(15, weight: .medium))
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
                Button(action: model.collapse) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
            }
            HelpLine(symbol: "phone.fill", title: "988", detail: "call or text, any time")
            HelpLine(symbol: "message.fill", title: "Crisis Text Line", detail: "text HOME to 741741")
            HelpLine(symbol: "app.fill", title: "Open the SilentHelp app", detail: nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Theme.blue)
    }
}

private struct StripButton: View {
    let title: String
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(13, weight: .medium))
                .foregroundStyle(tint == nil ? Color.white.opacity(0.9) : Theme.blueText)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .glassSurface(Capsule(), tint: tint)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct HelpLine: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.blueText)
                .frame(width: 18)
            Text(title).font(Theme.font(14, weight: .medium)).foregroundStyle(.white)
            if let detail {
                Text(detail).font(Theme.font(13)).foregroundStyle(Theme.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
