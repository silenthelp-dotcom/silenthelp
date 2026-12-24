// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import SwiftUI
import SilentHelpCore

/// The strip above the keys, laid out like the iOS predictive bar: same
/// background as the keyboard, hairline separators, a small SilentHelp blue
/// accent. Never takes focus or blocks typing; a keyboard without Full Access
/// cannot open URLs, so "Talk to SilentHelp" expands help lines in place as
/// plain text.
struct Strip: View {
    @ObservedObject var model: KeyboardModel
    let palette: KeyPalette

    var body: some View {
        Group {
            if let message = model.strip.message {
                if model.expanded { expandedPanel } else { prompt(message) }
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.strip)
        .animation(.easeOut(duration: 0.18), value: model.expanded)
    }

    private func accent(_ content: some View) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(palette.blue).frame(width: 3)
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { palette.separator.frame(height: 0.5) }
        .overlay(alignment: .bottom) { palette.separator.frame(height: 0.5) }
    }

    private func prompt(_ message: String) -> some View {
        accent(
            VStack(alignment: .leading, spacing: 9) {
                Text(message)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.keyText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 8) {
                    StripButton(title: "I'm joking", palette: palette, action: model.joking)
                    StripButton(title: "Talk to SilentHelp", palette: palette, accent: true, action: model.talk)
                    Spacer(minLength: 0)
                }
            }
        )
        .accessibilityElement(children: .contain)
    }

    private var expandedPanel: some View {
        accent(
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("You don't have to handle this alone.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.keyText)
                    Spacer(minLength: 4)
                    Button(action: model.collapse) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                }
                HelpLine(symbol: "phone.fill", title: "988", detail: "call or text, any time", palette: palette)
                HelpLine(symbol: "message.fill", title: "Crisis Text Line", detail: "text HOME to 741741", palette: palette)
                HelpLine(symbol: "app.fill", title: "Open the SilentHelp app", detail: nil, palette: palette)
            }
        )
    }
}

private struct StripButton: View {
    let title: String
    let palette: KeyPalette
    var accent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(accent ? Color.white : palette.keyText)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent ? palette.blue : palette.stripButton)
                    .shadow(color: palette.keyShadow, radius: 0, x: 0, y: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HelpLine: View {
    let symbol: String
    let title: String
    let detail: String?
    let palette: KeyPalette

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.blueText)
                .frame(width: 18)
            Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(palette.keyText)
            if let detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(palette.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
