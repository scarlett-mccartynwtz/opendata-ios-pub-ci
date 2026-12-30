import XCTest
@testable import OpenDATACore

final class V0119LitaLA_LRAndDuoLayoutTests: XCTestCase {

    // MARK: - LITA LA / LR 能力矩阵与 GeeFlow 对齐

    func testLitaLADualPumpWithHotWaterMatchesBA() {
        for fw in [nil, 211, 212, 220, 22419] {
            let la = WendougeeModelCapabilities(model: .litaLA, firmwareVersion: fw)
            let ba = WendougeeModelCapabilities(model: .litaBA, firmwareVersion: fw)
            XCTAssertTrue(la.supportsPressureControl)
            XCTAssertTrue(la.supportsFlowControl, "LITA LA 为双泵，必须支持变流 (fw=\(String(describing: fw)))")
            XCTAssertFalse(WendougeeMachineModel.litaLA.isSinglePump)
            XCTAssertTrue(la.supportsHotWater, "LITA LA 必须开放电控热水 1631")
            XCTAssertTrue(la.model.isLita)
            XCTAssertEqual(la.supportsAgileRing, ba.supportsAgileRing)
            XCTAssertEqual(la.profileFormat(), .legacy)
            XCTAssertEqual(la.profileFormat(overrideRaw: "packed"), .legacy, "LITA 强制 legacy 曲线格式")
        }
    }

    func testLitaLRSinglePumpWithHotWaterMatchesBR() {
        for fw in [nil, 211, 212, 220, 22419] {
            let lr = WendougeeModelCapabilities(model: .litaLR, firmwareVersion: fw)
            let br = WendougeeModelCapabilities(model: .litaBR, firmwareVersion: fw)
            XCTAssertTrue(lr.supportsPressureControl)
            XCTAssertFalse(lr.supportsFlowControl, "LITA LR 为单泵，必须禁用变流 (fw=\(String(describing: fw)))")
            XCTAssertTrue(WendougeeMachineModel.litaLR.isSinglePump)
            XCTAssertTrue(lr.supportsHotWater, "LITA LR 必须开放电控热水 1631")
            XCTAssertTrue(lr.model.isLita)
            XCTAssertEqual(lr.supportsAgileRing, br.supportsAgileRing)
            XCTAssertEqual(lr.profileFormat(), .legacy)
        }
    }

    func testNonHotWaterModelsNeverExposeHotWater() {
        XCTAssertFalse(WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18800).supportsHotWater)
        XCTAssertFalse(WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 220).supportsHotWater)
        XCTAssertFalse(WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 220).supportsHotWater)
    }

    func testDiscoveryAndInferenceForLAandLR() {
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA_LA_AABBCCDDEEFF"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA LR 001122334455"))
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA_LA_54F300112233"), .litaLA)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA-LR-001122334455"), .litaLR)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "Wendougee LITA LA V1"), .litaLA)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA LR_54FE"), .litaLR)
    }

    func testProfileBlockerAndVisibilityPolicyOnLAandLR() {
        let la = WendougeeModelCapabilities(model: .litaLA, firmwareVersion: 220)
        let lr = WendougeeModelCapabilities(model: .litaLR, firmwareVersion: 220)
        let pStage = BrewStage(label: "萃取", duration: 20, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)
        let fStage = BrewStage(label: "变流", duration: 15, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 0)
        let mixed = BrewProfile(name: "变压变流", brewTempC: 93, finishKind: .weight, finishValue: 36, stages: [pStage, fStage])
        let pressureOnly = BrewProfile(name: "恒压", brewTempC: 93, finishKind: .weight, finishValue: 36, stages: [pStage])

        XCTAssertNil(la.profileBlocker(mixed), "LA 双泵允许变流曲线")
        let lrReason = lr.profileBlocker(mixed)
        XCTAssertNotNil(lrReason, "LR 单泵必须拒绝变流曲线")
        XCTAssertTrue(lrReason?.contains("LITA LR") ?? false, "拦截提示应指明 LR 机型名，实际：\(String(describing: lrReason))")
        XCTAssertNil(lr.profileBlocker(pressureOnly))

        // 单泵隐藏变流复用 supportsFlowControl 门控：LR 与 BR 一致收敛，LA 与 BA 完整展示，不修改持久化原曲线
        let all = [pressureOnly, mixed]
        XCTAssertEqual(SinglePumpVisibilityPolicy.visibleProfiles(all, supportsFlowControl: lr.supportsFlowControl).count, 1)
        XCTAssertEqual(SinglePumpVisibilityPolicy.visibleProfiles(all, supportsFlowControl: la.supportsFlowControl).count, 2)
        let normalizedLR = SinglePumpVisibilityPolicy.pressureOnlyDraft(mixed)
        XCTAssertTrue(normalizedLR.stages.allSatisfy { $0.priority == .pressure && $0.flow == 0 })
    }

    // MARK: - iPhone Duo 与全机型工作台路由

    func testOrdinaryIPhonePortraitNeverChangesLayout() {
        // 现售所有普通 iPhone 宽度（SE 375 / 标准 390·393 / Pro Max 430·440），含含 rail 或全宽场景
        for w in [320.0, 360.0, 375.0, 390.0, 393.0, 402.0, 414.0, 428.0, 430.0, 440.0] {
            for h in [500.0, 600.0, 700.0, 800.0, 900.0] where h >= w {
                let mode = StudioAdaptiveLayoutPolicy.extractionBenchMode(width: w, height: h, horizontalRegular: false, rightSafeInset: 0)
                XCTAssertEqual(mode, .phonePortrait, "普通 iPhone 竖屏 \(w)x\(h) 必须保持原 portraitBench")
            }
        }
    }

    func testOrdinaryIPhoneLandscapeAndIPadKeepLegacyBenches() {
        // 大屏 iPhone 横屏（扣 108 rail 后宽 ≥700）继续走原 compactLandscapeBench
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 744, height: 390, horizontalRegular: false), .compactPhoneLandscape)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 766, height: 402, horizontalRegular: false), .compactPhoneLandscape)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 824, height: 430, horizontalRegular: false), .compactPhoneLandscape)
        // 普通 iPad 竖屏全屏（≥730 宽）保持原 portraitBench；横屏保持 ipadLandscapeBench
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 744, height: 1100, horizontalRegular: true), .phonePortrait)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 820, height: 1180, horizontalRegular: true), .phonePortrait)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 965, height: 700, horizontalRegular: true), .ipadStackedLandscape)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 1112, height: 820, horizontalRegular: true), .ipadStackedLandscape)
    }

    func testDuoFourPosturesRouteToDedicatedLayouts() {
        // Duo 外屏竖屏（iOS 27.1 SDK 右侧竖向状态栏占宽约 90pt，实际可用宽约 370pt，rightSafeInset ≈ 90+）
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 370, height: 510, horizontalRegular: false, rightSafeInset: 94), .outerCompactPortrait)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 466, height: 500, horizontalRegular: false, rightSafeInset: 90), .outerCompactPortrait)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 466, height: 500, horizontalRegular: false, rightSafeInset: 0), .phonePortrait, "宽 466 但无右侧状态栏安全区的窗口不误触外屏布局")
        // 普通 iPhone SE 矮竖屏（h≈527）rightSafeInset == 0，绝不误判为 Duo 外屏
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 375, height: 527, horizontalRegular: false, rightSafeInset: 0), .phonePortrait)
        // Duo 外屏横屏走紧凑左 rail 后可用宽约 478、高约 420（内嵌可能更矮至 ~380）
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 478, height: 420, horizontalRegular: false), .outerCompactLandscape)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 526, height: 380, horizontalRegular: false), .outerCompactLandscape)
        // Duo 内屏竖屏：宽约 669，高约 700~850，horizontalRegular = true
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 669, height: 703, horizontalRegular: true), .widePortrait)
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 645, height: 820, horizontalRegular: true), .widePortrait)
        // Duo 内屏横屏：扣左 rail 后约 783×630，实测 iPad 布局一屏完整呈现
        XCTAssertEqual(StudioAdaptiveLayoutPolicy.extractionBenchMode(width: 783, height: 630, horizontalRegular: true), .ipadStackedLandscape)
    }

    func testDuoHomeAdaptiveRules() {
        // Duo 外屏竖屏首页（宽约 370、rightSafeInset ≈ 94）命中紧凑；普通 iPhone 右侧安全区为 0 永不命中
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homePortraitCompact(width: 370, height: 490, rightSafeInset: 94))
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homePortraitCompact(width: 466, height: 504, rightSafeInset: 0))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homePortraitCompact(width: 375, height: 527, rightSafeInset: 0))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homePortraitCompact(width: 440, height: 600, rightSafeInset: 0))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homePortraitCompact(width: 370, height: 780, rightSafeInset: 94), "偏高窗口不命中")
        // Duo 外屏横屏走左 rail 后实测 HomeView 可用框约 486×376 命中紧凑横屏；普通手机横屏（SE 559 / mini 584 / 大屏 ≥616）不命中
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 486, height: 376))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 559, height: 340))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 584, height: 340))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 692, height: 390))
        // Duo 内屏横屏过渡框实测 HomeView 可用框约 699×570 命中紧凑横屏，避免非紧凑 roomy 分支右侧溢出；普通 iPad 横屏不命中
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 699, height: 570))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: 1026, height: 680))
        // 首页朝向分流：内屏竖屏近方形可用框 669×655 走竖屏骨架；内屏横屏 699×570 走横屏骨架；普通手机/iPad 不变
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: 669, height: 655))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: 699, height: 570))
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: 390, height: 700))
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: 744, height: 1100))
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: 1026, height: 680))
    }
}

final class V0120TrailingSideNavTests: XCTestCase {
    func testDuoOuterPortraitUsesTrailingSideNav() {
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 382, height: 644, rightSafeInset: 84))
        XCTAssertTrue(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 360, height: 580, rightSafeInset: 64))
    }

    func testOtherDevicesDoNotUseTrailingSideNav() {
        // 普通 iPhone 竖屏：rightSafeInset == 0
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 393, height: 852, rightSafeInset: 0))
        // Duo 内屏竖屏：无右侧竖向状态栏安全区
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 669, height: 835, rightSafeInset: 0))
        // Duo 内屏横屏：w > h（虽有 rS=84，但横屏仍走左侧 rail）
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 867, height: 635, rightSafeInset: 84))
        // 外屏横屏：w > h
        XCTAssertFalse(StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(width: 594, height: 432, rightSafeInset: 0))
    }
}
