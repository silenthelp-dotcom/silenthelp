import SwiftUI

struct TopBar: View {
    let title: String
    var onMenu: () -> Void = {}
    /// When set, the leading button is a back chevron instead of the menu.
    var onBack: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onBack ?? onMenu) {
                Image(systemName: onBack == nil ? "line.3.horizontal" : "chevron.left")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .glassSurface(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(onBack == nil ? "Menu" : "Back")
            Text(title)
                .font(Theme.font(17, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            GlassPill(text: "On-device")
        }
        .padding(.horizontal, Theme.sidePadding)
        .padding(.top, 8)
        .padding(.bottom, Theme.sidePadding)
    }
}
