import SwiftUI

/// Builds external directory searches. Opens links only on tap; no network calls here.
struct CareView: View {
    @Environment(\.openURL) private var openURL
    @State private var place = ""
    @State private var kind: CareKind = .adolescents
    @FocusState private var focused: Bool

    private var links: [(title: String, url: URL)] { CareSearch.links(place: place, kind: kind) }

    var body: some View {
        ScreenScaffold(title: "Find care") {
            Text("Therapist discovery").kickerStyle().fadeUp(index: 0)
            Text("Find options.\nAsk better questions.")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .fadeUp(index: 1)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(CareKind.allCases, id: \.self) { k in
                    Button { kind = k } label: {
                        HStack {
                            Text(k.label).font(Theme.font(15, weight: .medium))
                            Spacer()
                            if kind == k { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)) }
                        }
                        .foregroundStyle(kind == k ? .white : Theme.secondary)
                        .padding(.horizontal, 18).frame(minHeight: 44)
                        .glassSurface(Capsule(), selected: kind == k)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(kind == k ? .isSelected : [])
                }
            }
            .fadeUp(index: 2)

            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("City, state or ZIP code").kickerStyle()
                    TextField("", text: $place, prompt: Text("Aurora, Illinois").foregroundStyle(Theme.secondary))
                        .font(Theme.font(17)).foregroundStyle(.white)
                        .textContentType(.postalCode)
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit { focused = false }
                        .frame(minHeight: 36)
                    Text("Your place stays on this phone until you open a search.")
                        .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                }
            }
            .fadeUp(index: 3)

            if !links.isEmpty {
                VStack(spacing: 10) {
                    ForEach(links, id: \.title) { link in
                        Button { openURL(link.url) } label: {
                            GlassCard(radius: 24) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(link.title).font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                                        Text(link.url.host ?? "Apple Maps").font(Theme.font(13)).foregroundStyle(Theme.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(CareSearch.disclaimer).font(Theme.font(14, weight: .medium)).foregroundStyle(.white)
            Text("Listings and openings can be outdated. Insurance and age eligibility vary. Search providers receive location queries.")
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Questions to ask").font(Theme.font(17, weight: .medium)).foregroundStyle(.white)
                    ForEach(CareSearch.questionsToAsk, id: \.self) { q in
                        HStack(alignment: .top, spacing: 8) {
                            Text("•").foregroundStyle(Theme.kicker)
                            Text(q).font(Theme.font(15)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }

            Text("In a crisis? Call or text 988.")
                .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.urgent)
                .frame(maxWidth: .infinity, alignment: .center).padding(.top, 4)
        }
    }
}
