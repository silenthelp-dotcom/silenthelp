import SwiftUI

/// Pill style (10pt, 0.16em) intentionally differs from the 11pt/0.22em kicker style.
struct GlassPill: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(Theme.font(10, weight: .medium))
            .tracking(10 * 0.16)
            .textCase(.uppercase)
            .foregroundStyle(tint ?? .white.opacity(0.85))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassSurface(Capsule(), tint: tint)
    }
}
