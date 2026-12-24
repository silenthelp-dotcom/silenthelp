import XCTest

/// Find care must accept typing, pill selection and result taps (regression guard for
/// glass overlays swallowing touches).
@MainActor
final class CareUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testFindCareAcceptsTypingAndTaps() {
        let app = XCUIApplication()
        app.launchArguments += ["-openRoute", "care"]
        app.launch()

        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("60505")
        XCTAssertEqual(field.value as? String, "60505")

        let result = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Psychology Today'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), "result rows missing")

        let general = app.buttons["General therapists"]
        general.tap()
        XCTAssertTrue(general.isSelected, "pill did not select")

        result.tap()
        // Opening the https link hands off to Safari, which backgrounds the app.
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "result tap did nothing")
    }
}
