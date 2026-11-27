import XCTest

final class CompanionUITests: XCTestCase {
    func testSwitchingProvidersUpdatesTheActiveRow() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test"]
        app.launch()
        let alternative = app.buttons["Provider B"]
        XCTAssertTrue(alternative.waitForExistence(timeout: 10))
        alternative.tap()
        app.alerts.buttons["切换"].tap()
        XCTAssertTrue(app.staticTexts["Provider B"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Provider A"].exists)
    }
}
