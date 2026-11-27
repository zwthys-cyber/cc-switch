import XCTest

final class CompanionUITests: XCTestCase {
    func testWorkspaceRequiresHTTPS() {
        let app = XCUIApplication()
        app.launch()
        let address = app.textFields["workspace-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("http://example.com\n")
        XCTAssertTrue(app.staticTexts["请输入主机的 HTTPS 地址。"].waitForExistence(timeout: 10))
    }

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
