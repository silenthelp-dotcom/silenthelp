#if DEBUG
import SwiftUI

struct DesignGallery: View {
    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                TopBar(title: "Design")
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Design system").kickerStyle().fadeUp(index: 0)
                        Text("Quiet, private, on your device.")
                            .font(Theme.font(28, weight: .bold)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .fadeUp(index: 1)
                        Text("Secondary text sits at sixty percent white.")
                            .font(Theme.font(15)).foregroundStyle(Theme.secondary)
                            .fadeUp(index: 2)
                        GlassCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Card").kickerStyle()
                                Text("Unselected glass card, radius 32.")
                                    .font(Theme.font(15)).foregroundStyle(.white)
                            }
                        }.fadeUp(index: 3)
                        GlassCard(selected: true) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Selected").kickerStyle()
                                Text("Brighter border, 12% fill.")
                                    .font(Theme.font(15)).foregroundStyle(.white)
                            }
                        }.fadeUp(index: 4)
                        HStack(spacing: 12) {
                            GlassCard(radius: 24) { Text("Tile").font(Theme.font(15)).foregroundStyle(.white) }
                            GlassCard(radius: 24, selected: true) { Text("Tile on").font(Theme.font(15)).foregroundStyle(.white) }
                        }.fadeUp(index: 5)
                        HStack(spacing: 8) {
                            GlassPill(text: "On-device")
                            GlassPill(text: "Urgent", tint: Theme.urgent)
                            GlassPill(text: "Blue", tint: Theme.blue)
                        }.fadeUp(index: 6)
                        PrimaryButton(title: "Check a message") {}.fadeUp(index: 7)
                    }
                    .padding(.horizontal, Theme.sidePadding)
                    .padding(.bottom, Theme.sidePadding)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            assert(UIFont(name: "HelveticaNeue-Bold", size: 12) != nil, "HelveticaNeue-Bold missing")
            print("font HelveticaNeue-Bold resolves:", UIFont(name: "HelveticaNeue-Bold", size: 12) != nil,
                  "HelveticaNeue:", UIFont(name: "HelveticaNeue", size: 12) != nil)
        }
    }
}

#Preview { DesignGallery() }
#endif
