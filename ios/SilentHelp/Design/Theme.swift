import SwiftUI

enum Theme {
    static let black = Color(red: 0, green: 0, blue: 0)
    static let blue = Color(red: 0, green: 122 / 255, blue: 1)
    static let kicker = Color(red: 0x7a / 255, green: 0x93 / 255, blue: 0xad / 255)
    /// Readable blue for text on blue-tinted glass (#007aff itself is too dark there).
    static let blueText = Color(red: 0x7f / 255, green: 0xbf / 255, blue: 1)
    static let urgent = Color(red: 1, green: 0x6b / 255, blue: 0x6b / 255)
    static let secondary = Color.white.opacity(0.6)

    /// "Helvetica Now Var" is not bundled; falls back to Helvetica Neue.
    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "HelveticaNeue-Bold"
        case .semibold, .medium: name = "HelveticaNeue-Medium"
        case .light, .thin, .ultraLight: name = "HelveticaNeue-Light"
        default: name = "HelveticaNeue"
        }
        return .custom(name, size: size, relativeTo: .body)
    }

    static let sidePadding: CGFloat = 24
}

extension View {
    /// Uppercase kicker style: 11pt, tracking 0.22em.
    func kickerStyle() -> some View {
        self.font(Theme.font(11, weight: .medium))
            .tracking(11 * 0.22)
            .textCase(.uppercase)
            .foregroundStyle(Theme.kicker)
    }
}
