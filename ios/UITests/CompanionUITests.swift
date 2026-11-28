import XCTest

final class CompanionUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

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
        let chat = app.tabBars.buttons["对话"]
        XCTAssertTrue(chat.waitForExistence(timeout: 15))
        chat.tap()
        let input = app.descendants(matching: .any).matching(identifier: "native-chat-input").firstMatch
        if !input.waitForExistence(timeout: 5), !chat.isSelected { chat.tap() }
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText("Hello")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["Codex：模拟回复"].waitForExistence(timeout: 10))

        app.tabBars.buttons["会话"].tap()
        let session = app.staticTexts["测试会话"]
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        session.tap()
        XCTAssertTrue(app.staticTexts["主机会话正文"].waitForExistence(timeout: 10))
        app.tabBars.buttons["用量"].tap()
        XCTAssertTrue(app.staticTexts["累计用量"].waitForExistence(timeout: 10))
        app.tabBars.buttons["更多"].tap()
        XCTAssertTrue(app.buttons["连接设置"].waitForExistence(timeout: 10))

        app.tabBars.buttons["会话"].tap()
        XCTAssertTrue(app.staticTexts["主机会话正文"].waitForExistence(timeout: 10))
        app.buttons["会话操作"].tap()
        XCTAssertTrue(app.buttons["导出 Markdown"].waitForExistence(timeout: 10))
        app.buttons["导出 Markdown"].tap()
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "存储", "保存"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["主机会话正文"].waitForExistence(timeout: 15))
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

    func testNativeUsageOpensProviderRequestDetails() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-usage-ui-test"]
        app.launch()
        XCTAssertTrue(app.staticTexts["区间用量"].waitForExistence(timeout: 15))
        app.segmentedControls.buttons["供应商"].tap()
        let provider = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Usage Fixture")).firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 15))
        provider.tap()
        let model = app.staticTexts["fixture-model"]
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        model.tap()
        XCTAssertTrue(app.navigationBars["请求详情"].waitForExistence(timeout: 15))
        let status = app.descendants(matching: .any).matching(identifier: "usage-request-status").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.value as? String, "202")
    }

    func testNativeUsageConvertsCostsAndSyncsFromSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-usage-ui-test"]
        app.launch()

        let settings = app.buttons["usage-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let currency = app.buttons["usage-currency-picker"]
        XCTAssertTrue(currency.waitForExistence(timeout: 10))
        currency.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "CNY")).firstMatch.tap()
        let rateSource = app.buttons["usage-rate-source-picker"]
        XCTAssertTrue(rateSource.waitForExistence(timeout: 10))
        rateSource.tap()
        app.buttons["自动获取"].tap()
        let attribution = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "FloatRates")).firstMatch
        XCTAssertTrue(attribution.waitForExistence(timeout: 10))
        app.buttons["完成"].tap()

        let total = app.descendants(matching: .any).matching(identifier: "usage-total-cost").firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertEqual(total.value as? String, "CNY 3.36")

        settings.tap()
        let sync = app.buttons["usage-sync-now"]
        if !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        sync.tap()
        XCTAssertTrue(app.staticTexts["已导入 4 条记录。"].waitForExistence(timeout: 10))
    }

    func testNativeUsageCalendarShowsDailyActivity() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-usage-ui-test"]
        app.launch()
        let link = app.staticTexts["用量热力图"]
        XCTAssertTrue(app.staticTexts["区间用量"].waitForExistence(timeout: 15))
        if !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let previous = app.buttons["usage-calendar-previous"]
        XCTAssertTrue(previous.waitForExistence(timeout: 10))
        previous.tap()

        let calendar = Calendar(identifier: .gregorian)
        let current = calendar.dateInterval(of: .month, for: Date())!.start
        let last = calendar.date(byAdding: .month, value: -1, to: current)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = app.buttons["usage-calendar-day-" + formatter.string(from: last)]
        XCTAssertTrue(day.waitForExistence(timeout: 10))
        day.tap()

        let requests = app.descendants(matching: .any).matching(identifier: "usage-calendar-requests").firstMatch
        if !requests.isHittable { app.swipeUp() }
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        XCTAssertEqual(requests.value as? String, "11")
    }

    func testNativeSkillRepositoryDiscoveryAndInstall() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-skills-ui-test"]
        app.launch()
        let repository = app.staticTexts["sample/native-skills"]
        XCTAssertTrue(repository.waitForExistence(timeout: 15))
        repository.tap()
        let skill = app.staticTexts["Fixture Skill"]
        XCTAssertTrue(skill.waitForExistence(timeout: 15))
        skill.tap()
        let install = app.buttons["安装"]
        XCTAssertTrue(install.waitForExistence(timeout: 10))
        install.tap()
        let confirm = app.alerts.buttons["安装"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["已安装「Fixture Skill」。"].waitForExistence(timeout: 15))
    }

    func testNativeRoutingShowsStackModelsAndSavesPricing() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-routing-ui-test"]
        app.launch()
        let routing = app.staticTexts["路由与聚合"]
        XCTAssertTrue(routing.waitForExistence(timeout: 15))
        routing.tap()
        let member = app.staticTexts["Backup Fixture"]
        XCTAssertTrue(member.waitForExistence(timeout: 15))
        member.tap()
        XCTAssertTrue(app.staticTexts["fixture-backup-model"].waitForExistence(timeout: 10))
        app.navigationBars.buttons["主机管理"].tap()

        let pricing = app.staticTexts["模型定价"]
        XCTAssertTrue(pricing.waitForExistence(timeout: 10))
        pricing.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture Pricing")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let name = app.textFields["model-price-display-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText(" Revised")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["模型定价已保存。"].waitForExistence(timeout: 15))
    }

    func testNativeModelsDevSelectsAndSyncsPricing() {
        let app = XCUIApplication()
        app.launchArguments = ["--native-routing-ui-test"]
        app.launch()

        let pricing = app.staticTexts["模型定价"]
        XCTAssertTrue(pricing.waitForExistence(timeout: 15))
        pricing.tap()
        let syncSettings = app.staticTexts["models.dev 定价同步"]
        XCTAssertTrue(syncSettings.waitForExistence(timeout: 10))
        syncSettings.tap()
        let picker = app.staticTexts["选择模型"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        let model = app.buttons["models-dev-model-fixture/extra-model"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        model.tap()
        app.navigationBars.buttons["models.dev 定价"].tap()

        let save = app.buttons["models-dev-save"]
        let update = app.buttons["models-dev-sync"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(update.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["同步设置已保存。"].waitForExistence(timeout: 10))
        update.tap()
        app.buttons["同步定价"].tap()
        XCTAssertTrue(app.staticTexts["已同步 1 个模型，更新 1 条定价。"].waitForExistence(timeout: 10))
    }

}
