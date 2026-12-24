import SwiftUI

/// Stand-in for screens that land in later tasks (voice, care, weekly, wearables).
struct PlaceholderView: View {
    let title: String
    var body: some View {
        ScreenScaffold(title: title) {
            GlassCard {
                Text("Coming in this build")
                    .font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
            }
        }
    }
}
