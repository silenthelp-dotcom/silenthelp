import SwiftUI

struct PrimaryButton: View {
    let title: String
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(16, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .padding(.horizontal, 20)
                .background(Theme.blue, in: Capsule())
                .shadow(color: Theme.blue.opacity(0.35), radius: 24, x: 0, y: 6)
                .overlay {
                    if focused {
                        Capsule().strokeBorder(Theme.blue.opacity(0.8), lineWidth: 1)
                            .padding(-1.5)
                            .overlay(Capsule().strokeBorder(Theme.blue.opacity(0.25), lineWidth: 3).padding(-4))
                    }
                }
        }
        .buttonStyle(.plain)
        .focused($focused)
    }
}
