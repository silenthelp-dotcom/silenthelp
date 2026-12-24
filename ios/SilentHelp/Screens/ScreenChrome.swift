import SwiftUI
import SilentHelpCore

/// Backdrop + TopBar with a back chevron + scrolling column, shared by the Task 10 screens.
struct ScreenScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                TopBar(title: title, onBack: { dismiss() })
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { content() }
                        .padding(.horizontal, Theme.sidePadding)
                        .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
    }
}

/// The two exact result pills, plus a neutral one for gentle results.
struct ResultPills: View {
    let isJoke: Bool
    let alert: SilentHelpCore.Alert

    var body: some View {
        HStack(spacing: 8) {
            if alert == .urgent { GlassPill(text: "SERIOUS · URGENT", tint: Theme.urgent) }
            if isJoke { GlassPill(text: "FUNNY / JOKING", tint: Theme.blue, foreground: Theme.blueText) }
            if alert == .gentle && !isJoke { GlassPill(text: "Might be struggling") }
            if alert == .checkIn { GlassPill(text: "Worth a check-in") }
            if alert == .none && !isJoke { GlassPill(text: "Nothing worrying") }
        }
    }
}

/// Glass multi-line input with a placeholder.
struct GlassInput: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(Theme.font(16)).foregroundStyle(Theme.secondary)
                    .padding(.top, 8).padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(Theme.font(16)).foregroundStyle(.white)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
        }
        .padding(14)
        .glassSurface(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// Secondary glass capsule button (resource links, copy, contacts).
struct GlassButton: View {
    let title: String
    var systemImage: String? = nil
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 14, weight: .medium)) }
                Text(title).font(Theme.font(15, weight: .medium))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 14)
            .glassSurface(Capsule())
        }
        .buttonStyle(.plain)
    }
}

enum Links {
    static let call988 = URL(string: "tel:988")!
    static let text988 = URL(string: "sms:988")!
    static let textCTL = URL(string: "sms:741741&body=HOME")!
    static let call911 = URL(string: "tel:911")!
}

/// 988 call / text and Crisis Text Line. Present in every urgent surface.
struct CrisisButtons: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                GlassButton(title: "Call 988", systemImage: "phone.fill") { openURL(Links.call988) }
                GlassButton(title: "Text 988", systemImage: "message.fill") { openURL(Links.text988) }
            }
            GlassButton(title: "Text HOME to 741741", systemImage: "message.fill") { openURL(Links.textCTL) }
        }
    }
}
