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

    func testNativeWorkspaceChatAndHostViews() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-ui-test"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["对话"].waitForExistence(timeout: 10))
        app.tabBars.buttons["对话"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "native-chat-input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Hello")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["Codex：模拟回复"].waitForExistence(timeout: 10))

        app.tabBars.buttons["会话"].tap()
        let session = app.staticTexts["测试会话"]
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        session.tap()
        XCTAssertTrue(app.staticTexts["主机会话正文"].waitForExistence(timeout: 10))
        app.buttons["会话操作"].tap()
        XCTAssertTrue(app.buttons["导出 Markdown"].waitForExistence(timeout: 10))
        app.buttons["导出 Markdown"].tap()
        XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout: 10) || app.buttons["Cancel"].exists)
        let cancel = app.buttons["取消"].exists ? app.buttons["取消"] : app.buttons["Cancel"]
        cancel.tap()
        app.tabBars.buttons["用量"].tap()
        XCTAssertTrue(app.staticTexts["累计用量"].waitForExistence(timeout: 10))
        app.tabBars.buttons["更多"].tap()
        XCTAssertTrue(app.buttons["连接设置"].waitForExistence(timeout: 10))
    }

    func testBundledPresetOpensEditorWithEmptySecureCredential() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-preset-ui-test"]
        app.launch()
        let preset = app.buttons.matching(identifier: "provider-preset").firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 15))
        preset.tap()
        XCTAssertTrue(app.secureTextFields["API Key"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["保存"].isEnabled)
    }
}
