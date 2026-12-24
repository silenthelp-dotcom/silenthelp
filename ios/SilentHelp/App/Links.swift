import Foundation

enum Links {
    static let call988 = URL(string: "tel:988")!
    static let text988 = URL(string: "sms:988")!
    static let textCTL = URL(string: "sms:741741&body=HOME")!
    static let call911 = URL(string: "tel:911")!

    /// iCloud share link for the "Check with SilentHelp" shortcut.
    /// TODO(Task 18): founder creates the shared shortcut on device and pastes the URL here.
    static let shortcutURL: URL? = nil
}
