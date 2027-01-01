import XCTest

final class CurveLibraryTapUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    private func snap(_ name: String, app: XCUIApplication) {
        let att = XCTAttachment(screenshot: app.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    @MainActor
    private func dismissAlertsIfNeeded(_ app: XCUIApplication) {
        for l in ["允许", "好", "以后", "以后再说", "暂不", "OK"] {
            let b = app.buttons[l].firstMatch
            if b.exists && b.isHittable {
                b.tap()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    @MainActor
    private func tapCurvesTab(_ app: XCUIApplication) {
        let exact = app.buttons.matching(NSPredicate(format: "label == %@", "曲线")).allElementsBoundByIndex
        for b in exact where b.exists && b.isHittable {
            print("UITEST_TAP_CURVES_LABEL frame=\(b.frame)")
            b.tap()
            Thread.sleep(forTimeInterval: 2.5)
            return
        }
        let navBtns = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "duoSideNav_")).allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        for b in navBtns where b.exists {
            if b.label.contains("曲线") || b.identifier.lowercased().contains("curve") {
                if b.isHittable {
                    b.tap()
                    Thread.sleep(forTimeInterval: 2.5)
                    return
                }
            }
        }
        if navBtns.count >= 2 && navBtns[1].isHittable {
            navBtns[1].tap()
            Thread.sleep(forTimeInterval: 2.5)
        }
    }

    @MainActor
    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo"]
        app.launch()
        Thread.sleep(forTimeInterval: 4.0)
        dismissAlertsIfNeeded(app)
        return app
    }

    @MainActor
    private func openFirstCurve(app: XCUIApplication) -> Bool {
        tapCurvesTab(app)
        Thread.sleep(forTimeInterval: 2.5)
        let rowPred = NSPredicate(format: "identifier BEGINSWITH %@", "curve_row_")
        let firstRow = app.buttons.matching(rowPred).firstMatch
        _ = firstRow.waitForExistence(timeout: 6)
        snap("01_curves_list", app: app)
        if firstRow.exists {
            if firstRow.isHittable {
                firstRow.tap()
            } else {
                firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        Thread.sleep(forTimeInterval: 2.5)
        let ok = app.buttons["detail_share_btn"].waitForExistence(timeout: 4)
        print("OPEN_FIRST_RESULT=\(ok)")
        return ok
    }

    @MainActor
    func test01_ListTapOpensDetail() throws {
        let app = launchFresh()
        tapCurvesTab(app)
        Thread.sleep(forTimeInterval: 2.5)
        let rowPred = NSPredicate(format: "identifier BEGINSWITH %@", "curve_row_")
        let firstRow = app.buttons.matching(rowPred).firstMatch
        _ = firstRow.waitForExistence(timeout: 6)
        snap("01_curves_list", app: app)
        if firstRow.exists {
            if firstRow.isHittable {
                firstRow.tap()
            } else {
                firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        Thread.sleep(forTimeInterval: 2.5)
        let opened = app.buttons["detail_share_btn"].exists
        if !opened {
            // 若直接点元素没进去，拍下来后尝试直接用绝对屏幕坐标点第一行中心
            snap("01b_after_first_tap_retry", app: app)
            let candidates = app.buttons.matching(rowPred).allElementsBoundByIndex.filter { $0.exists }
            print("UITEST_VISIBLE_CURVE_ROWS=\(candidates.count)")
            for c in candidates.prefix(3) {
                print("UITEST_CURVE_ROW_INFO id=\(c.identifier) label=\(c.label) frame=\(c.frame) hittable=\(c.isHittable)")
            }
        }
        snap("02_detail_after_row1", app: app)
        print("UITEST_DETAIL_OPENED=\(opened)")
        XCTAssertTrue(opened, "点击第一条曲线未打开详情页")
    }

    @MainActor
    func test02_StageCardOpensQuickEdit() throws {
        let app = launchFresh()
        let opened = openFirstCurve(app: app)
        XCTAssertTrue(opened, "未进入详情页，无法测试阶段快调")
        guard opened else { return }
        snap("03_detail_top", app: app)
        let stage0 = app.buttons["detail_stage_card_0"]
        for _ in 0..<3 {
            if stage0.exists && stage0.isHittable { break }
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertTrue(stage0.waitForExistence(timeout: 3), "未找到 detail_stage_card_0")
        if stage0.isHittable {
            stage0.tap()
        } else if stage0.exists {
            stage0.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        Thread.sleep(forTimeInterval: 2.0)
        let saveBtn = app.buttons["保存此段参数"]
        let sheetOpen = saveBtn.waitForExistence(timeout: 5) || app.staticTexts["保存此段参数"].exists
        print("UITEST_STAGE_SHEET_OPENED=\(sheetOpen)")
        snap("04_stage_quick_edit", app: app)
        XCTAssertTrue(sheetOpen, "点击阶段卡后未弹出保存此段参数面板")
    }

    @MainActor
    func test03_ShareCardAndSecondRow() throws {
        let app = launchFresh()
        let opened = openFirstCurve(app: app)
        XCTAssertTrue(opened, "未进入详情页，无法测试分享")
        guard opened else { return }
        let shareBtn = app.buttons["detail_share_btn"]
        for _ in 0..<3 {
            if shareBtn.exists && shareBtn.isHittable { break }
            app.swipeDown()
            Thread.sleep(forTimeInterval: 0.8)
        }
        if shareBtn.isHittable {
            shareBtn.tap()
        } else if shareBtn.exists {
            shareBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        Thread.sleep(forTimeInterval: 2.5)
        let styleLight = app.buttons["share_style_porcelain"]
        let shareCardBtn = app.buttons["share_action_card"]
        let shareOk = styleLight.waitForExistence(timeout: 5) || shareCardBtn.exists
        print("UITEST_SHARE_PAGE_OPENED=\(shareOk)")
        snap("05_share_porcelain", app: app)
        XCTAssertTrue(shareOk, "分享工作台未打开")

        let styleDark = app.buttons["share_style_obsidian"]
        for _ in 0..<3 {
            if styleDark.exists && styleDark.isHittable { break }
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
        }
        if styleDark.exists && styleDark.isHittable {
            styleDark.tap()
            Thread.sleep(forTimeInterval: 1.0)
            app.swipeDown()
            Thread.sleep(forTimeInterval: 0.8)
            snap("06_share_obsidian", app: app)
        }

        let doneBtn = app.buttons["完成"].firstMatch
        if doneBtn.exists && doneBtn.isHittable {
            doneBtn.tap()
        } else {
            app.swipeDown()
        }
        Thread.sleep(forTimeInterval: 2.0)
        let backBtn = app.buttons["detail_back_btn"]
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
            Thread.sleep(forTimeInterval: 2.0)
        }
        let rowPred = NSPredicate(format: "identifier BEGINSWITH %@", "curve_row_")
        let rows = app.buttons.matching(rowPred).allElementsBoundByIndex.filter { $0.exists }
        print("UITEST_ROWS_AFTER_BACK=\(rows.count)")
        if rows.count > 1 {
            let second = rows[1]
            if second.isHittable {
                second.tap()
            } else {
                second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            Thread.sleep(forTimeInterval: 2.5)
            let secondOk = app.buttons["detail_share_btn"].exists
            print("UITEST_SECOND_ROW_OPENED=\(secondOk)")
            snap("07_second_curve_opened", app: app)
            XCTAssertTrue(secondOk, "第二条曲线点击后未打开详情")
        }
    }
}
