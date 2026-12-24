// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import Foundation

/// Phrases the user tapped "I'm joking" on, in the keyboard's own sandboxed
/// `UserDefaults` (not the app group: nothing leaves the extension).
/// `KeyboardPolicy` still never lets these hide a real risk signal.
final class JokePrefs: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "jokedPatterns"
    static let limit = 200

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var patterns: Set<String> { Set(defaults.stringArray(forKey: key) ?? []) }

    func add(_ phrases: [String]) {
        var list = defaults.stringArray(forKey: key) ?? []
        for p in phrases where !p.isEmpty && !list.contains(p) { list.append(p) }
        defaults.set(Array(list.suffix(Self.limit)), forKey: key)
    }

    func removeAll() { defaults.removeObject(forKey: key) }
}
#endif
