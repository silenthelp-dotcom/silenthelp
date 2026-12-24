import XCTest

/// Drives the real SilentHelp keyboard extension in the simulator: adds it in
/// Settings, switches to it in the DEBUG -keyboardHost text view, types with
/// its keys and checks nothing is dropped. Opt-in (it changes Settings):
/// `TEST_RUNNER_KEYBOARD_E2E=1 xcodebuild test ... -only-testing:SilentHelpUITests/KeyboardExtensionUITests`
/// Screenshots go to `TEST_RUNNER_KEYBOARD_SHOTS` (a directory) when set.
@MainActor
final class KeyboardExtensionUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["KEYBOARD_E2E"] != nil, "opt-in: set TEST_RUNNER_KEYBOARD_E2E=1")
    }

    func testTypingWithTheExtension() throws {
        addKeyboardInSettings()
        for scheme in (env["KEYBOARD_SCHEMES"] ?? "dark,light").split(separator: ",").map(String.init) {
            let app = XCUIApplication()
            app.launchArguments = ["-keyboardHost", "-keyboardText", "", "-keyboardScheme", scheme]
            app.launch()
            let text = app.textViews["keyboardHost"]
            XCTAssertTrue(text.waitForExistence(timeout: 10))
            switchToSilentHelp(app)
            shot("ext_\(scheme)_empty")

            // 20 characters as fast as XCUITest can tap; none may be dropped.
            let word = "thequickbrownfoxjump"
            // Auto-capitalized: the first key shows (and types) a capital.
            for (i, c) in word.enumerated() { app.keys[i == 0 ? c.uppercased() : String(c)].tap() }
            XCTAssertEqual(text.value as? String, "T" + word.dropFirst(), "dropped or reordered keys")
            clear(app, count: word.count)

            for (i, c) in "helo".enumerated() { app.keys[i == 0 ? c.uppercased() : String(c)].tap() }
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertTrue(app.buttons["Hello"].exists, "no suggestion for Helo")
            shot("ext_\(scheme)_helo")
            clear(app, count: 4)

            for (i, c) in "i have the pills saved up".enumerated() {
                if c == " " { app.keys["space"].tap() } else { app.keys[i == 0 ? c.uppercased() : String(c)].tap() }
            }
            XCTAssertTrue(app.buttons["Talk to SilentHelp"].waitForExistence(timeout: 5), "strip did not show")
            shot("ext_\(scheme)_strip")
            app.terminate()
        }
    }

    private func clear(_ app: XCUIApplication, count: Int) {
        let del = app.keys["delete"]
        for _ in 0..<count { del.tap() }
    }

    private func switchToSilentHelp(_ app: XCUIApplication) {
        let ours = app.keys["more, numbers"]  // Apple's key is just "more"
        for _ in 0..<4 where !ours.waitForExistence(timeout: 2) {
            let globe = app.buttons["Next keyboard"]
            if globe.exists { globe.tap() }
        }
        XCTAssertTrue(ours.waitForExistence(timeout: 5), "SilentHelp keyboard not active")
    }

    private func addKeyboardInSettings() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let general = settings.cells.staticTexts["General"].firstMatch
        if !general.waitForExistence(timeout: 5) { settings.swipeUp() }
        general.tap()
        settings.cells.staticTexts["Keyboard"].firstMatch.tap()
        settings.cells.staticTexts["Keyboards"].firstMatch.tap()
        let added = settings.cells.matching(NSPredicate(format: "label CONTAINS 'SilentHelp'")).firstMatch
        if added.waitForExistence(timeout: 2) {
            settings.terminate()
            return
        }
        settings.cells["AddNewKeyboard"].firstMatch.tap()
        let entry = settings.cells["com.silenthelp.app"].firstMatch
        if !entry.waitForExistence(timeout: 3) { settings.swipeUp() }
        entry.tap()
        settings.terminate()
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = env["KEYBOARD_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
