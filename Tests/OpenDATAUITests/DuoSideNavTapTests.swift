import XCTest

final class DuoSideNavTapTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testTrailingGlassNavButtonsAreTappableOutsideSafeArea() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo"]
        app.launch()
        sleep(5)

        print("UITEST_APP_FRAME: \(app.frame)")
        let sideSettings = app.buttons["duoSideNav_settings"]
        XCTAssertTrue(sideSettings.waitForExistence(timeout: 8), "未找到右侧竖向导航设置按钮（当前可能不是 Duo 外屏竖屏右侧导航布局）")
        print("UITEST_SETTINGS_BTN_FRAME: \(sideSettings.frame) exists=\(sideSettings.exists) isHittable=\(sideSettings.isHittable)")

        // 验证 1：XCUITest 元素点击「设置」
        sideSettings.tap()
        let appearanceSection = app.staticTexts["外观与导航"]
        let appeared = appearanceSection.waitForExistence(timeout: 6)
        print("UITEST_AFTER_TAP_SETTINGS: appearanceSection.exists=\(appeared)")
        XCTAssertTrue(appeared, "点击右侧「设置」后未进入设置页（外观与导航未出现）")

        // 验证 2：纯屏幕绝对坐标 tap「首页」中心（x=424pt, y=279pt，位于右侧状态栏安全区 x>382 内）
        let homePoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 424, dy: 279))
        homePoint.tap()
        sleep(3)
        let stillInSettings = appearanceSection.exists
        let boilerVisible = app.staticTexts["冲泡锅炉"].waitForExistence(timeout: 5)
        print("UITEST_AFTER_ABS_TAP_HOME: stillInSettings=\(stillInSettings) boilerVisible=\(boilerVisible)")
        XCTAssertFalse(stillInSettings, "绝对坐标点击右侧「首页」后仍停留在设置页")
        XCTAssertTrue(boilerVisible, "绝对坐标点击右侧「首页」后未看到首页冲泡锅炉")
    }
}
