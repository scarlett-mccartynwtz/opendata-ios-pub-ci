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
    private func launchAndTapCurves() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DuoDemo"]
        app.launch()
        Thread.sleep(forTimeInterval: 3.0)

        let exact = app.buttons.matching(NSPredicate(format: "label == %@", "曲线")).allElementsBoundByIndex
        var tapped = false
        for b in exact where b.exists && b.isHittable {
            print("UITEST_TAP_CURVES_LABEL frame=\(b.frame)")
            b.tap()
            tapped = true
            break
        }
        if !tapped {
            let navBtns = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "duoSideNav_")).allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
            for b in navBtns where b.exists {
                if b.label.contains("曲线") || b.identifier.lowercased().contains("curve") {
                    b.tap()
                    tapped = true
                    break
                }
            }
            if !tapped && navBtns.count >= 2 {
                navBtns[1].tap()
            }
        }
        Thread.sleep(forTimeInterval: 3.0)
        return app
    }

    @MainActor
    private func tapFirstCurveRow(app: XCUIApplication) {
        let rowPred = NSPredicate(format: "identifier BEGINSWITH %@", "curve_row_")
        let firstRow = app.buttons.matching(rowPred).firstMatch
        _ = firstRow.waitForExistence(timeout: 5)
        if firstRow.exists {
            if firstRow.isHittable {
                firstRow.tap()
            } else {
                firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        Thread.sleep(forTimeInterval: 2.5)
    }

    @MainActor
    func testA_DetailOpensAndShareCardClean() throws {
        let app = launchAndTapCurves()
        snap("01_curves_list", app: app)
        tapFirstCurveRow(app: app)

        let shareBtn = app.buttons["detail_share_btn"]
        let detailOk = shareBtn.waitForExistence(timeout: 5)
        print("UITEST_DETAIL_OPENED=\(detailOk)")
        snap("02_detail_opened", app: app)
        XCTAssertTrue(detailOk, "点击曲线行后未打开详情页")
        guard detailOk else { return }

        if shareBtn.isHittable {
            shareBtn.tap()
        } else {
            shareBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        Thread.sleep(forTimeInterval: 2.5)
        let styleLight = app.buttons["share_style_porcelain"]
        let shareOk = styleLight.waitForExistence(timeout: 5)
        print("UITEST_SHARE_PAGE_OPENED=\(shareOk)")
        snap("03_share_card_porcelain", app: app)
        XCTAssertTrue(shareOk, "分享工作台未打开")
    }

    @MainActor
    func testB_StageCardOpensQuickEdit() throws {
        let app = launchAndTapCurves()
        tapFirstCurveRow(app: app)
        let detailOk = app.buttons["detail_share_btn"].waitForExistence(timeout: 5)
        print("UITEST_B_DETAIL_OPENED=\(detailOk)")
        guard detailOk else { return }

        let stage0 = app.buttons["detail_stage_card_0"]
        if stage0.exists {
            if stage0.isHittable {
                stage0.tap()
            } else {
                stage0.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        } else {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 1.0)
            if stage0.exists {
                stage0.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        Thread.sleep(forTimeInterval: 2.5)
        let saveBtn = app.buttons["保存此段参数"]
        let sheetOpen = saveBtn.waitForExistence(timeout: 5) || app.staticTexts["保存此段参数"].exists
        print("UITEST_STAGE_SHEET_OPENED=\(sheetOpen)")
        snap("04_stage_quick_edit", app: app)
        XCTAssertTrue(sheetOpen, "点击阶段卡后未弹出本段参数快调面板")
    }
}
