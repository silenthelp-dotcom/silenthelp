import SwiftUI

/// Glass surface background used by cards, tiles and pills.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var selected = false
    var tint: Color? = nil

    static func border(selected: Bool) -> LinearGradient {
        let hi = selected ? 0.60 : 0.45, mid = selected ? 0.25 : 0.15
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(hi), location: 0),
                .init(color: .white.opacity(mid), location: 0.25),
                .init(color: .white.opacity(0), location: 0.45),
                .init(color: .white.opacity(0), location: 0.55),
                .init(color: .white.opacity(mid), location: 0.75),
                .init(color: .white.opacity(hi), location: 1),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular.tint(tint?.opacity(0.25)).interactive(false), in: shape)
                .overlay(shape.fill(Color.white.opacity(selected ? 0.12 : 0)).allowsHitTesting(false))
                .overlay { if selected { shape.strokeBorder(Self.border(selected: true), lineWidth: 1.4).allowsHitTesting(false) } }
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color.white.opacity(selected ? 0.12 : 0.01))
                        if let tint { shape.fill(tint.opacity(0.18)) }
                    }
                }
                .overlay {
                    // inner top highlight, inset by the hairline width so it sits inside the border
                    shape.inset(by: 1.4).strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(selected ? 0.20 : 0.10), .clear],
                                       startPoint: .top, endPoint: .center),
                        lineWidth: 1)
                    .allowsHitTesting(false)
                }
                .overlay { shape.strokeBorder(Self.border(selected: selected), lineWidth: 1.4).allowsHitTesting(false) }
                .clipShape(shape)
        }
    }
}

extension View {
    func glassSurface<S: InsettableShape>(_ shape: S, selected: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, selected: selected, tint: tint))
    }
}

struct GlassCard<Content: View>: View {
    var radius: CGFloat = 32
    var selected = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(RoundedRectangle(cornerRadius: radius, style: .continuous), selected: selected)
    }
}
