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
    func testCurveRowOpensDetailStageEditableAndShareWorkbenchClean() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo"]
        app.launch()
        sleep(5)

        let tabPred = NSPredicate(format: "label CONTAINS %@", "曲线")
        let candTabs = app.buttons.matching(tabPred).allElementsBoundByIndex
        let screenH = app.frame.height
        var bottomTab: XCUIElement? = nil
        for b in candTabs where b.exists && b.frame.minY > screenH * 0.65 {
            bottomTab = b
        }
        if let tab = bottomTab {
            print("UITEST_TAP_CURVES_TAB: label=\(tab.label) frame=\(tab.frame)")
            tab.tap()
        } else {
            print("UITEST_CURVES_TAB_NOT_FOUND count=\(candTabs.count)")
        }
        sleep(3)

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
        sleep(2)

        let shareBtn = app.buttons["detail_share_btn"]
        let editBtn = app.buttons["detail_edit_btn"]
        let backBtn = app.buttons["detail_back_btn"]
        let opened = shareBtn.waitForExistence(timeout: 6)
        XCTAssertTrue(opened, "点击曲线行后详情页未打开（detail_share_btn 未出现）")
        print("UITEST_DETAIL_OPENED: share=\(shareBtn.exists) edit=\(editBtn.exists) back=\(backBtn.exists)")
        snap("02_detail_opened", app: app)

        let stage0 = app.buttons["detail_stage_card_0"]
        if !stage0.exists {
            app.swipeUp()
            sleep(1)
        }
        var stageSheetOpened = false
        if stage0.waitForExistence(timeout: 4) && stage0.isHittable {
            stage0.tap()
            sleep(2)
            stageSheetOpened = app.buttons["保存此段参数"].waitForExistence(timeout: 4)
        } else {
            app.swipeUp()
            sleep(1)
            if stage0.exists && stage0.isHittable {
                stage0.tap()
                sleep(2)
                stageSheetOpened = app.buttons["保存此段参数"].waitForExistence(timeout: 4)
            }
        }
        print("UITEST_STAGE_SHEET_OPENED=\(stageSheetOpened)")
        XCTAssertTrue(stageSheetOpened, "点击阶段卡后未弹出本段参数快调面板")
        if stageSheetOpened {
            snap("03_stage_quick_edit", app: app)
            let cancelBtn = app.buttons["取消"].firstMatch
            if cancelBtn.exists && cancelBtn.isHittable {
                cancelBtn.tap()
                sleep(1.5)
            }
        }

        for _ in 0..<3 {
            if shareBtn.exists && shareBtn.isHittable { break }
            app.swipeDown()
            sleep(0.5)
        }

        if shareBtn.waitForExistence(timeout: 4) {
            if shareBtn.isHittable {
                shareBtn.tap()
            } else {
                shareBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            sleep(2)
            let styleDark = app.buttons["share_style_obsidian"]
            let styleLight = app.buttons["share_style_porcelain"]
            let shareCardBtn = app.buttons["share_action_card"]
            let sharePageOk = styleDark.waitForExistence(timeout: 6) || shareCardBtn.waitForExistence(timeout: 4)
            print("UITEST_SHARE_PAGE_OPENED=\(sharePageOk) darkBtn=\(styleDark.exists) lightBtn=\(styleLight.exists)")
            XCTAssertTrue(sharePageOk, "点击分享后分享工作台未出现")
            snap("05_share_porcelain", app: app)
            if styleDark.exists && styleDark.isHittable {
                styleDark.tap()
                sleep(1)
                snap("06_share_obsidian", app: app)
            }
            let doneBtn = app.buttons["完成"].firstMatch
            if doneBtn.exists && doneBtn.isHittable {
                doneBtn.tap()
            } else {
                app.swipeDown()
            }
            sleep(2)
        }

        let backAgain = app.buttons["detail_back_" + "btn"]
        if backAgain.exists && backAgain.isHittable {
            backAgain.tap()
            sleep(2)
        }
        let rowsAfterBack = app.buttons.matching(rowPred).allElementsBoundByIndex
        print("UITEST_AFTER_BACK_ROWS_COUNT=\(rowsAfterBack.count)")
        XCTAssertFalse(rowsAfterBack.isEmpty, "返回后未回到曲线列表")
        if rowsAfterBack.count > 1 {
            let second = rowsAfterBack[1]
            if second.isHittable { second.tap() }
            sleep(2)
            let openedSecond = app.buttons["detail_share_btn"].waitForExistence(timeout: 5)
            print("UITEST_SECOND_ROW_OPENED=\(openedSecond)")
            XCTAssertTrue(openedSecond, "第二条曲线点击后未打开详情")
            snap("07_second_curve_opened", app: app)
        }
    }
}
