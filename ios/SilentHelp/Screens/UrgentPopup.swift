import SwiftUI
import SilentHelpCore

/// Shown over IncomingView for urgent items. Dismissal is stored on the IncomingItem
/// (`AppStore.dismissPopup`) so it stays dismissed after relaunch.
struct UrgentPopup: View {
    let level: Int
    let sender: String?
    let onDismiss: () -> Void

    static func shouldShow(_ item: IncomingItem?) -> Bool {
        guard let item, !item.dismissed else { return false }
        return Decision.alert(level: item.level, tier3: item.result.tier3) == .urgent
    }

    private var name: String { NotificationCopy.name(sender) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.55).ignoresSafeArea()
                .onTapGesture {}  // modal: only the buttons dismiss
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    GlassPill(text: "SERIOUS · URGENT", tint: Theme.urgent)
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .glassSurface(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                Text("This sounds serious")
                    .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                Text("\(name) might not be safe right now. You don't have to handle this alone — get a trusted adult involved, and reach out to 988 if they could be in danger.")
                    .font(Theme.font(15)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                CrisisButtons()
                DraftInMessagesButton(recipient: AppStore.shared.settings.trustedContact, message: DraftCopy.friend)
                Button("Not now", action: onDismiss)
                    .font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .padding(24)
            .glassSurface(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .accessibilityAddTraits(.isModal)
    }
}
