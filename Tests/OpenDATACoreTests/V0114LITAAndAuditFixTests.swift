import XCTest
@testable import OpenDATACore

/// v0.10.14 LITA 真机新 bug 修复与审查报告合入项回归测试（纯 Core 策略层，可在 swift test 直接验证）。
final class V0114LITAAndAuditFixTests: XCTestCase {

    // MARK: - LITA 手动定压保险丝不再预浸秒杀，同时保持 Legacy 段表 + reg87=2 协议不变
    func testManualPressureVolumeFuseBoundsAndLegacyPlanUnchanged() throws {
        for sec in [1.0, 2.0, 4.0, 12.0, 15.0, 30.0, 60.0, 110.0] {
            let p = LITAControlPolicy.manualPressureProfile(timeS: sec, pressureBar: 9.0, brewTempC: 92)
            XCTAssertEqual(p.finishKind, .volume)
            XCTAssertTrue(p.finishValue >= 110 && p.finishValue <= 240, "\(sec)s 保险丝应在 110...240mL：\(p.finishValue)")
            XCTAssertEqual(p.stages.count, 1)
            XCTAssertEqual(p.stages[0].priority, .pressure)
            XCTAssertTrue((5...65).contains(p.stages[0].duration))
            XCTAssertTrue(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)

            let plan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true)
            XCTAssertEqual(plan.base, 2048)
            XCTAssertEqual(plan.writes[0].address, 2048)
            XCTAssertEqual(plan.writes[0].values.count, 7)
            XCTAssertEqual(plan.writes[0].values[0], 1, "LITA 水量模式表头 header[0]=1 不变")
            XCTAssertEqual(plan.writes[0].values[4], Int(p.finishValue.rounded()))
            XCTAssertEqual(plan.writes[0].values[5], 0)
            XCTAssertEqual(plan.writes.last?.address, 87)
            XCTAssertEqual(plan.writes.last?.values, [2], "reg 87 real_mode=2 不变")
        }
        XCTAssertEqual(LITAControlPolicy.manualPressureVolumeFuseMl(timeS: .nan), 139)
        XCTAssertEqual(LITAControlPolicy.manualPressureVolumeFuseMl(timeS: 60, doseG: .infinity), 240)
    }

    // MARK: - LITA 状态读取优先分段读 coil 193，绝不以跨块单帧 B:00 为主
    func testLITAStatusReadOrderPrioritizesMode2SegmentedCoil193() {
        for pref in [0, 1, 2, 99, -5] {
            let order = LITAControlPolicy.litaStatusReadModeOrder(preferred: pref)
            XCTAssertEqual(order.first, 2, "LITA 必须优先 mode 2（182+7 与 193+8 分段读）")
            XCTAssertEqual(order.sorted(), [0, 1, 2], "三种读法恰好各出现一次：\(order)")
        }
        // 原纯函数签名与 DATA-S 顺序契约保持不动（兼容历史断言）
        XCTAssertEqual(LITAControlPolicy.statusReadModeOrder(preferred: 0), [0, 1, 2])
    }

    // MARK: - reg 15 恢复绝不为 4（自由模式请求残留）
    func testSafeRestoredReg15NeverRestoresFreeModeFour() {
        XCTAssertEqual(LITAControlPolicy.safeRestoredReg15(nil), 0)
        XCTAssertEqual(LITAControlPolicy.safeRestoredReg15(4), 0)
        XCTAssertEqual(LITAControlPolicy.safeRestoredReg15(9), 0)
        XCTAssertEqual(LITAControlPolicy.safeRestoredReg15(-1), 0)
        for v in 0...3 { XCTAssertEqual(LITAControlPolicy.safeRestoredReg15(v), v) }
    }

    // MARK: - DATA-S 脉冲与表头格式零回归
    func testDataSPulseWidthAndProfileHeaderRemainUntouched() throws {
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 50)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 85)
        XCTAssertEqual(LITAControlPolicy.litaThirdPulseHoldMs, 115)
        for ov in [nil, 0, 35, 70, 500] as [Int?] {
            XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: ov), 100, "DATA-S 恒为 100ms 脉冲")
        }
        let dp = BrewProfile(name: "DATA-S称重", brewTempC: 93, finishKind: .weight, finishValue: 36,
                             stages: [BrewStage(label: "萃取", duration: 30, priority: .pressure, pressure: 9, flow: 0, waitAfter: 0)])
        let dsPlan = try ProfileCompiler.buildPlan(profile: dp, format: .legacy, isLita: false, litaScaleAssisted: true, litaDoseG: 20)
        XCTAssertEqual(dsPlan.writes.first?.values[0], 0)
        XCTAssertEqual(dsPlan.writes.first?.values[4], 0)
        XCTAssertEqual(dsPlan.writes.first?.values[5], 36)
    }

    // MARK: - M10 / L6 / L9 外部数值绝不触发 Int(Double) 崩溃或绕过校验
    func testInputSafetyRejectsNonFiniteHugeAndBooleanValues() {
        XCTAssertEqual(InputSafety.safeInt(Double.nan, default: 7), 7)
        XCTAssertEqual(InputSafety.safeInt(Double.infinity, default: 7), 7)
        XCTAssertEqual(InputSafety.safeInt(-Double.infinity, default: 7), 7)
        XCTAssertEqual(InputSafety.safeInt(1e300, default: 0), Int(InputSafety.maxSafeExactIntDouble))
        XCTAssertEqual(InputSafety.safeInt(-1e300, default: 0), -Int(InputSafety.maxSafeExactIntDouble))
        XCTAssertEqual(InputSafety.safeInt(from: true, default: 3, min: 0, max: 10), 3)
        XCTAssertEqual(InputSafety.safeInt(from: false as NSNumber, default: 3, min: 0, max: 10), 3)
        XCTAssertEqual(InputSafety.safeInt(from: "not_a_number", default: 4, min: 0, max: 10), 4)
        XCTAssertEqual(InputSafety.safeInt(from: "8.6", default: 0, min: 0, max: 10), 9)
        XCTAssertEqual(InputSafety.finiteDouble(from: Double.nan, default: 92), 92)
        XCTAssertEqual(InputSafety.finiteDouble(from: "inf", default: 92), 92)
        XCTAssertEqual(InputSafety.finiteDouble(from: "93.5", default: 92), 93.5)
        XCTAssertEqual(InputSafety.finiteDouble(from: true, default: 92), 92)
        XCTAssertTrue(InputSafety.constantTimeEquals("token-123", "token-123"))
        XCTAssertFalse(InputSafety.constantTimeEquals("token-123", "token-124"))
        XCTAssertFalse(InputSafety.constantTimeEquals("token-123", "token"))

        XCTAssertNil(JSONValue.number(Double.nan).doubleValue)
        XCTAssertNil(JSONValue.number(Double.infinity).doubleValue)
        XCTAssertNil(JSONValue.string("nan").doubleValue)
        XCTAssertEqual(JSONValue.number(42.5).doubleValue, 42.5)

        let badP = BrewProfile(name: "非法压", brewTempC: 92, finishKind: .weight, finishValue: 36,
                               stages: [BrewStage(label: "A", duration: 10, priority: .pressure, pressure: .infinity, flow: 0, waitAfter: 0)])
        XCTAssertFalse(ProfileCompiler.validationErrors(badP).isEmpty, "pressure=inf 必须被校验拒绝")
        let badF = BrewProfile(name: "非法流", brewTempC: 92, finishKind: .weight, finishValue: 36,
                               stages: [BrewStage(label: "A", duration: 10, priority: .flow, pressure: 0, flow: .nan, waitAfter: 0)])
        XCTAssertFalse(ProfileCompiler.validationErrors(badF).isEmpty, "flow=NaN 必须被校验拒绝")

        let san = ProfileSanitizer.sanitize(badP, maxPressure: 12, maxFlow: 10).profile
        XCTAssertTrue(san.stages[0].pressure.isFinite, "ProfileSanitizer 必须把非有限压力收敛为有限值")
    }

    // MARK: - M33 MCP 23 工具 inputSchema 与参数完整同源（required 键全部在 properties 内，执行器读取键齐全）
    func testMCPAndAIToolSchemasAreCompleteAndSelfConsistent() throws {
        let mcp = OHToolSchemas.mcpDescriptors()
        XCTAssertEqual(mcp.count, 23)
        var seen = Set<String>()
        for entry in mcp {
            let name = try XCTUnwrap(entry["name"] as? String)
            XCTAssertTrue(seen.insert(name).inserted, "工具重名：\(name)")
            let schema = try XCTUnwrap(entry["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            let props = try XCTUnwrap(schema["properties"] as? [String: Any])
            let req = (schema["required"] as? [String]) ?? []
            for r in req {
                XCTAssertNotNil(props[r], "\(name) 的 required 键 \(r) 不在 properties 中（严格 MCP 客户端会直接拒调）")
            }
        }

        func mcpProps(_ name: String) throws -> [String: Any] {
            let found = mcp.first { ($0["name"] as? String) == name }
            let schema = found?["inputSchema"] as? [String: Any]
            return (schema?["properties"] as? [String: Any]) ?? [:]
        }
        XCTAssertEqual(Set(try mcpProps("get_extraction_samples").keys), Set(["shotId", "maxPoints"]))
        XCTAssertTrue(try mcpProps("update_brew_review").keys.contains("notes"))
        XCTAssertTrue(try mcpProps("update_brew_review").keys.contains("tasteTags"))
        XCTAssertTrue(try mcpProps("propose_brew_review").keys.contains("reviewText"))
        XCTAssertTrue(try mcpProps("propose_brew_review").keys.contains("rating"))
        for k in ["batchId", "name", "remainingGrams", "doseGrams", "restTargetDays", "roastDateISO", "grindNote", "brewStyle"] {
            XCTAssertTrue(try mcpProps("upsert_bean_batch").keys.contains(k), "upsert_bean_batch 缺少 \(k)")
        }
        for k in ["batchId", "doseGrams"] {
            XCTAssertTrue(try mcpProps("set_prepared_dose").keys.contains(k))
        }
        let saveProps = try mcpProps("save_custom_curve")
        XCTAssertTrue(saveProps.keys.contains("replace"))
        XCTAssertTrue(saveProps.keys.contains("id"))
        let stagesSchema = try XCTUnwrap(saveProps["stages"] as? [String: Any])
        let stageItems = try XCTUnwrap(stagesSchema["items"] as? [String: Any])
        let stageProps = try XCTUnwrap(stageItems["properties"] as? [String: Any])
        XCTAssertTrue(stageProps.keys.contains("stageWeightG"), "stage 必须包含 stageWeightG")

        // AI function calling 描述同样 required ⊆ properties
        for def in OHToolSchemas.aiDescriptors() {
            let fn = try XCTUnwrap(def["function"] as? [String: Any])
            let name = try XCTUnwrap(fn["name"] as? String)
            let params = try XCTUnwrap(fn["parameters"] as? [String: Any])
            let props = (params["properties"] as? [String: Any]) ?? [:]
            for r in (params["required"] as? [String]) ?? [] {
                XCTAssertNotNil(props[r], "AI 工具 \(name) required \(r) 不在 properties")
            }
        }
    }

    // MARK: - M11 收件箱去重限容与 M31 部分字段合并纯逻辑
    func testAuditSafetyPureHelpers() {
        struct Item { let key: String }
        let existing = (0..<60).map { Item(key: "k\($0)") }
        let merged = AuditSafety.boundedProposalInbox(existing, inserting: Item(key: "k5")) { $0.key }
        XCTAssertEqual(merged.count, AuditSafety.proposalInboxLimit)
        XCTAssertEqual(merged.first?.key, "k5")
        XCTAssertEqual(merged.filter { $0.key == "k5" }.count, 1, "同 key 旧提案必须去重")

        let base = ["roastLevel": "中烘", "origin": "埃塞"]
        let mergedDict = AuditSafety.mergeProvidedFields(base, overrides: ["origin": "肯尼亚"])
        XCTAssertEqual(mergedDict, ["roastLevel": "中烘", "origin": "肯尼亚"], "未传字段必须保留原值")

        XCTAssertEqual(AuditSafety.quarantinedFilename(original: "shots.json", timestamp: 123456), "shots.json.corrupt-123456")
    }
    func testResidualPressureBlockerFailsClosedOnNonFinite() {
        XCTAssertNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 0.0))
        XCTAssertNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 2.5))
        XCTAssertNotNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 5.0))
        XCTAssertNotNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: Double.nan))
        XCTAssertNotNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: Double.infinity))
        XCTAssertNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: Double.nan, isMockMode: true))
    }
}
