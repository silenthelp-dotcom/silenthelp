import SwiftUI

struct Backdrop: View {
    private static let image: UIImage? = Bundle.main.path(forResource: "brain-bg", ofType: "jpg").flatMap { UIImage(contentsOfFile: $0) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.black
                if let ui = Self.image {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(1.1)
                        .blur(radius: 12)
                        .clipped()
                }
                Color.black.opacity(0.45)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
