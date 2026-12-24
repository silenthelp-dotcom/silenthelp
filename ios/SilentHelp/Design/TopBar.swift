import SwiftUI

struct TopBar: View {
    let title: String
    var onMenu: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onMenu) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .glassSurface(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Menu")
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
