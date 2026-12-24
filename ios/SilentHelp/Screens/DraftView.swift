import SwiftUI
import UIKit
import MessageUI
import ContactsUI

enum DraftKind: Hashable { case myself, friend }

/// Trusted-adult message copy. Opening a draft never sends anything.
enum DraftCopy {
    /// From Check text / voice: app.py `/api/escalation/draft` body, adapted for a text message.
    static let myself = """
    Hi, I'm reaching out through SilentHelp. Some of what I've been writing lately suggests I'm going through a really hard time, and I think I could use some support.

    Would you have time to check in with me soon?

    If it's urgent: 988 (call or text) or text HOME to 741741.
    """

    /// From IncomingView / HelperView / the urgent popup.
    static let friend = "Hi, I'm worried about a friend. They've said some things that make me think they might not be safe, and I don't know what to do. Can we talk soon?\n\nIf it's urgent: 988 (call or text) or text HOME to 741741."

    static func body(_ kind: DraftKind) -> String { kind == .myself ? myself : friend }

    /// Keeps digits and a leading "+"; nil for nothing usable.
    static func phone(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = t.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return (t.hasPrefix("+") ? "+" : "") + digits
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Fallback when Messages compose is unavailable: `sms:<number>&body=<text>` opens a draft.
    static func smsURL(to recipient: String?, body: String) -> URL? {
        let b = body.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return URL(string: "sms:\(phone(recipient) ?? "")&body=\(b)")
    }
}

/// MFMessageComposeViewController: the user reviews and sends (or cancels) themselves.
struct MessageComposeView: UIViewControllerRepresentable {
    let recipients: [String]
    let body: String
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.recipients = recipients
        vc.body = body
        vc.messageComposeDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            onFinish()
        }
    }
}

/// Blue "Draft in Messages": compose sheet when available, else the `sms:&body=` URL.
struct DraftInMessagesButton: View {
    let recipient: String?
    let message: String
    var title = "Draft in Messages"
    @State private var composing = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        PrimaryButton(title: title) {
            if MFMessageComposeViewController.canSendText() {
                composing = true
            } else if let url = DraftCopy.smsURL(to: recipient, body: message) {
                openURL(url)
            }
        }
        .sheet(isPresented: $composing) {
            MessageComposeView(recipients: DraftCopy.phone(recipient).map { [$0] } ?? [], body: message) {
                composing = false
            }
            .ignoresSafeArea()
        }
    }
}

/// Presents CNContactPickerViewController from the top view controller (it does not work
/// embedded in a SwiftUI sheet). No Contacts permission is needed; only the tapped number is read.
@MainActor
final class ContactPicker: NSObject, CNContactPickerDelegate {
    static let shared = ContactPicker()
    private var onPick: ((String) -> Void)?

    func present(onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        let picker = CNContactPickerViewController()
        picker.delegate = self
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == 'phoneNumbers'")
        Self.topViewController()?.present(picker, animated: true)
    }

    nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contactProperty: CNContactProperty) {
        let number = (contactProperty.value as? CNPhoneNumber)?.stringValue
        MainActor.assumeIsolated {
            if let number { onPick?(number) }
            onPick = nil
        }
    }

    nonisolated func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
        MainActor.assumeIsolated { onPick = nil }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
}

/// Trusted-adult draft. Two variants: about me (Check text / voice) or about a friend.
struct DraftView: View {
    let kind: DraftKind
    @State private var contact = ""
    @State private var message = ""
    @State private var loaded = false

    var body: some View {
        ScreenScaffold(title: "Trusted adult") {
            Text(kind == .myself ? "Reach out" : "Get help for a friend").kickerStyle().fadeUp(index: 0)
            Text(kind == .myself ? "Let someone you trust know." : "You don't have to handle this alone.")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .fadeUp(index: 1)

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("To").kickerStyle()
                    TextField("", text: $contact, prompt: Text("Phone number").foregroundStyle(Theme.secondary))
                        .font(Theme.font(17)).foregroundStyle(.white)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    GlassButton(title: "Choose from Contacts", systemImage: "person.crop.circle") {
                        ContactPicker.shared.present { contact = $0 }
                    }
                }
            }
            .fadeUp(index: 2)

            Text("Message").kickerStyle().fadeUp(index: 3)
            GlassInput(text: $message, placeholder: "").fadeUp(index: 3)

            DraftInMessagesButton(recipient: contact, message: message).fadeUp(index: 4)
            Text("Opens a draft in Messages. Nothing is sent until you tap send.")
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .fadeUp(index: 5)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            contact = AppStore.shared.settings.trustedContact ?? ""
            message = DraftCopy.body(kind)
        }
    }
}
