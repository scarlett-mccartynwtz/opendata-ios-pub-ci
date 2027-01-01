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
        let labels = ["允许", "好", "以后", "以后再说", "暂不", "OK"]
        for l in labels {
            let b = app.buttons[l].firstMatch
            if b.exists && b.isHittable {
                b.tap()
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
    }

    @MainActor
    private func openCurvesTab(_ app: XCUIApplication) -> Bool {
        Thread.sleep(forTimeInterval: 1.0)
        dismissAlertsIfNeeded(app)
        let exact = app.buttons.matching(NSPredicate(format: "label == %@", "曲线")).allElementsBoundByIndex
        for b in exact where b.exists && b.isHittable {
            print("UITEST_TAP_CURVES_EXACT: frame=\(b.frame)")
            b.tap()
            Thread.sleep(forTimeInterval: 2.5)
            return true
        }
        // Duo 右侧竖排导航兜底：打印所有 duoSideNav_ 按钮
        let navBtns = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "duoSideNav_")).allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
        for b in navBtns {
            print("UITEST_DUO_NAV_ITEM: id=\(b.identifier) label=\(b.label) frame=\(b.frame)")
        }
        for b in navBtns where b.exists {
            if b.label.contains("曲线") || b.identifier.lowercased().contains("curve") {
                if b.isHittable {
                    b.tap()
                    Thread.sleep(forTimeInterval: 2.5)
                    return true
                }
            }
        }
        // 若 label 为空，右侧竖排第 2 个通常是曲线（第 1 个是首页）
        if navBtns.count >= 2 && navBtns[1].isHittable {
            print("UITEST_TAP_DUO_NAV_SECOND_FALLBACK: frame=\(navBtns[1].frame)")
            navBtns[1].tap()
            Thread.sleep(forTimeInterval: 2.5)
            return true
        }
        return false
    }

    @MainActor
    func testCurveRowOpensDetailStageEditableAndShareWorkbenchClean() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo"]
        app.launch()
        Thread.sleep(forTimeInterval: 4.0)
        dismissAlertsIfNeeded(app)
        print("UITEST_APP_FRAME: \(app.frame)")
        snap("00_launch_screen", app: app)

        let tabOk = openCurvesTab(app)
        print("UITEST_CURVES_TAB_TAPPED=\(tabOk)")

        let rowPred = NSPredicate(format: "identifier BEGINSWITH %@", "curve_row_")
        let firstRow = app.buttons.matching(rowPred).firstMatch
        let hasRow = firstRow.waitForExistence(timeout: 8)
        XCTAssertTrue(hasRow, "曲线列表未出现 curve_row_ 行按钮")
        print("UITEST_FIRST_ROW: exists=\(firstRow.exists) hittable=\(firstRow.isHittable) frame=\(firstRow.frame)")
        snap("01_curves_list", app: app)
        if firstRow.isHittable {
            firstRow.tap()
        } else if firstRow.exists {
            firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        Thread.sleep(forTimeInterval: 2.0)

        let shareBtn = app.buttons["detail_share_btn"]
        let editBtn = app.buttons["detail_edit_btn"]
        let backBtn = app.buttons["detail_back_btn"]
        let opened = shareBtn.waitForExistence(timeout: 6)
        XCTAssertTrue(opened, "点击曲线行后详情页未打开（detail_share_btn 未出现）")
        print("UITEST_DETAIL_OPENED: share=\(shareBtn.exists) edit=\(editBtn.exists) back=\(backBtn.exists)")
        snap("02_detail_opened", app: app)

        let stage0 = app.buttons["detail_stage_card_0"]
        if !stage0.exists || !stage0.isHittable {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 1.0)
        }
        var stageSheetOpened = false
        if stage0.waitForExistence(timeout: 4) && stage0.isHittable {
            stage0.tap()
            Thread.sleep(forTimeInterval: 2.0)
            stageSheetOpened = app.buttons["保存此段参数"].waitForExistence(timeout: 5) || app.staticTexts["保存此段参数"].waitForExistence(timeout: 2)
        }
        print("UITEST_STAGE_SHEET_OPENED=\(stageSheetOpened)")
        XCTAssertTrue(stageSheetOpened, "点击阶段卡后未弹出本段参数快调面板")
        if stageSheetOpened {
            snap("03_stage_quick_edit", app: app)
            let cancelBtn = app.buttons["取消"].firstMatch
            if cancelBtn.exists && cancelBtn.isHittable {
                cancelBtn.tap()
            } else {
                app.swipeDown()
            }
            Thread.sleep(forTimeInterval: 2.0)
        }

        for _ in 0..<3 {
            if shareBtn.exists && shareBtn.isHittable { break }
            app.swipeDown()
            Thread.sleep(forTimeInterval: 1.0)
        }

        if shareBtn.waitForExistence(timeout: 4) {
            if shareBtn.isHittable {
                shareBtn.tap()
            } else {
                shareBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            Thread.sleep(forTimeInterval: 2.5)
            let styleLight = app.buttons["share_style_porcelain"]
            let shareCardBtn = app.buttons["share_action_card"]
            let sharePageOk = styleLight.waitForExistence(timeout: 6) || shareCardBtn.waitForExistence(timeout: 4)
            print("UITEST_SHARE_PAGE_OPENED=\(sharePageOk) lightBtn=\(styleLight.exists) cardBtn=\(shareCardBtn.exists)")
            XCTAssertTrue(sharePageOk, "点击分享后分享工作台未出现")
            snap("05_share_porcelain", app: app)

            let styleDark = app.buttons["share_style_obsidian"]
            if styleDark.waitForExistence(timeout: 3) {
                if !styleDark.isHittable {
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 1.0)
                }
                if styleDark.isHittable {
                    styleDark.tap()
                    Thread.sleep(forTimeInterval: 1.2)
                    app.swipeDown()
                    Thread.sleep(forTimeInterval: 0.8)
                    snap("06_share_obsidian", app: app)
                }
            }
            let doneBtn = app.buttons["完成"].firstMatch
            if doneBtn.exists && doneBtn.isHittable {
                doneBtn.tap()
            } else {
                app.swipeDown()
            }
            Thread.sleep(forTimeInterval: 2.0)
        }

        if backBtn.exists && !backBtn.isHittable {
            // 若 sheet 还残留，再下拉一次
            app.swipeDown()
            Thread.sleep(forTimeInterval: 1.5)
        }
        if backBtn.exists && backBtn.isHittable {
            backBtn.tap()
            Thread.sleep(forTimeInterval: 2.0)
        }
        let rowsAfterBack = app.buttons.matching(rowPred).allElementsBoundByIndex
        print("UITEST_AFTER_BACK_ROWS_COUNT=\(rowsAfterBack.count)")
        XCTAssertFalse(rowsAfterBack.isEmpty, "返回后未回到曲线列表")
        if rowsAfterBack.count > 1 {
            let second = rowsAfterBack[1]
            if second.isHittable {
                second.tap()
            } else {
                second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            Thread.sleep(forTimeInterval: 2.0)
            let openedSecond = app.buttons["detail_share_btn"].waitForExistence(timeout: 5)
            print("UITEST_SECOND_ROW_OPENED=\(openedSecond)")
            XCTAssertTrue(openedSecond, "第二条曲线点击后未打开详情")
            snap("07_second_curve_opened", app: app)
        }
        print("UITEST_ALL_STEPS_DONE=True")
    }
}
