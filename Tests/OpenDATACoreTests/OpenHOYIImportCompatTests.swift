import XCTest
@testable import OpenDATACore

final class OpenHOYIImportCompatTests: XCTestCase {

    func testImportOpenHOYIPlainPressureCurve() {
        let json = """
        {
          "schema": 1,
          "kind": "openhoyi.local-curve",
          "id": "c-1",
          "name": "浅烘耶加 9bar",
          "temperatureC": 93,
          "targetHundredthsGram": 3600,
          "controlMode": "pressure",
          "category": "浅烘",
          "stages": [
            {"target": 90, "waterTenthsMl": 100},
            {"target": 80, "waterTenthsMl": 220}
          ]
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves, "导入失败: \(String(describing: p.parseError)) \(p.rejected.map { $0.reason })")
        let profile = p.candidates[0].profile
        XCTAssertEqual(profile.brewTempC, 93)
        XCTAssertEqual(profile.finishKind, .weight)
        XCTAssertEqual(profile.finishValue, 36.0, accuracy: 0.01)
        XCTAssertEqual(profile.stages.count, 2)
        XCTAssertEqual(profile.stages[0].pressure, 9.0, accuracy: 0.01)
        XCTAssertEqual(profile.stages[1].pressure, 8.0, accuracy: 0.01)
        XCTAssertFalse(profile.isPourOverSeq == true)
        XCTAssertTrue(ProfileCompiler.validationErrors(profile).isEmpty)
    }

    func testImportOpenHOYIConfigurationFlowAndWaterLimit() {
        let json = """
        {
          "schema": 3,
          "kind": "openhoyi.local-curve",
          "name": "变流预设",
          "temperatureC": 91,
          "targetHundredthsGram": 3200,
          "totalWaterLimitMl": 45,
          "controlMode": "pressure",
          "configuration": {
            "pressureLogic": true,
            "variableFlowLogic": true,
            "firstSegmentFlowMode": false,
            "preinfusionSeconds": 8,
            "firstDurationSeconds": 6,
            "compensationHundredthsGram": 0
          },
          "stages": [
            {"target": 30, "waterTenthsMl": 40},
            {"target": 50, "waterTenthsMl": 160},
            {"target": 85, "waterTenthsMl": 250}
          ]
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves, "导入失败: \(p.rejected.map { $0.reason })")
        let profile = p.candidates[0].profile
        XCTAssertEqual(profile.stages.count, 3)
        XCTAssertEqual(profile.stages[0].priority, .pressure)
        XCTAssertEqual(profile.stages[1].priority, .flow)
        XCTAssertEqual(profile.stages[1].flow, 5.0, accuracy: 0.01)
        XCTAssertEqual(profile.stages[2].priority, .flow)
        XCTAssertEqual(profile.totalWaterMl, 45.0)
        XCTAssertTrue((profile.stages[0].waitAfter) >= 8)
        XCTAssertTrue(ProfileCompiler.validationErrors(profile).isEmpty)
    }

    func testImportOpenHOYIAdvancedProfileKeepsMixedPressureFlow() {
        let json = """
        {
          "schema": 4,
          "kind": "openhoyi.local-curve",
          "name": "Turbo 高流快萃",
          "temperatureC": 94,
          "targetHundredthsGram": 4000,
          "controlMode": "pressure",
          "stages": [{"target": 90, "waterTenthsMl": 300}],
          "advancedProfile": {
            "profileName": "Turbo",
            "finalTargetWeightHundredthsGram": 4000,
            "stages": [
              {"action": "pressure_constant", "targetTenths": 80, "ramp": true, "startTargetTenths": 30, "exitType": "time", "exitValue": 5, "waitSeconds": 0},
              {"action": "flow", "targetTenths": 45, "ramp": false, "startTargetTenths": 0, "exitType": "weight", "exitValue": 2000, "waitSeconds": 0},
              {"action": "pressure_constant", "targetTenths": 60, "ramp": false, "startTargetTenths": 0, "exitType": "time", "exitValue": 10, "waitSeconds": 0}
            ]
          }
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves, "高级曲线导入失败: \(p.rejected.map { $0.reason })")
        let profile = p.candidates[0].profile
        XCTAssertEqual(profile.stages.count, 3)
        XCTAssertEqual(profile.stages[0].priority, .pressure)
        XCTAssertEqual(profile.stages[1].priority, .flow)
        XCTAssertEqual(profile.stages[1].flow, 4.5, accuracy: 0.01)
        XCTAssertEqual(profile.stages[2].priority, .pressure)
        XCTAssertTrue(profile.stages[0].pressureRampEnabled ?? false)
        XCTAssertTrue(ProfileCompiler.validationErrors(profile).isEmpty, "\(ProfileCompiler.validationErrors(profile))")
    }

    func testImportOpenHOYIAutoPourSequence() {
        let json = """
        {
          "schema": 1,
          "kind": "openhoyi.curve-sequence",
          "id": "seq-1",
          "name": "三段手冲",
          "targetHundredthsGram": 22000,
          "doseTenthsGram": 150,
          "mode": "auto-pour",
          "autoPour": {
            "pours": 3,
            "waterPerPourMl": 70,
            "firstPourMl": 50,
            "flowTenthsMlPerSecond": 40,
            "cycleEverySeconds": 30,
            "firstCycleSeconds": 40,
            "startTemperatureC": 92,
            "laterTemperatureC": 88,
            "changeAtPour": 2,
            "doseTenthsGram": 150
          }
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves, "手冲编排导入失败: \(p.rejected.map { $0.reason }) \(String(describing: p.parseError))")
        let profile = p.candidates[0].profile
        XCTAssertTrue(profile.isPourOverSeq == true)
        XCTAssertEqual(profile.pourOverMode, "machine")
        XCTAssertEqual(profile.stages.count, 3)
        XCTAssertEqual(profile.stages[0].targetWaterMl, 50.0)
        XCTAssertEqual(profile.stages[0].tempC, 92.0)
        XCTAssertEqual(profile.stages[1].tempC, 88.0)
        XCTAssertTrue(ProfileCompiler.validationErrors(profile).isEmpty)
    }

    func testImportOpenHOYICustomGroupSequence() {
        let inner1 = """
        {"schema": 1, "kind": "openhoyi.local-curve", "name": "内段A", "temperatureC": 92, "targetHundredthsGram": 2000, "controlMode": "pressure", "stages": [{"target": 60, "waterTenthsMl": 100}, {"target": 90, "waterTenthsMl": 150}]}
        """
        let json = """
        {
          "schema": 1,
          "kind": "openhoyi.curve-sequence",
          "id": "cg-1",
          "name": "双段组合",
          "targetHundredthsGram": 3600,
          "mode": "custom-group",
          "customGroup": {
            "groupRepeatCount": 1,
            "steps": [
              {"sourceCurveId": "a", "stepName": "A", "curve": \(inner1), "repeatCount": 1, "restAfterSeconds": 5},
              {"sourceCurveId": "a", "stepName": "B", "curve": \(inner1), "repeatCount": 1, "restAfterSeconds": 0}
            ]
          }
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves, "组合编排导入失败: \(p.rejected.map { $0.reason })")
        let profile = p.candidates[0].profile
        XCTAssertEqual(profile.stages.count, 4)
        XCTAssertEqual(profile.finishValue, 36.0, accuracy: 0.01)
        XCTAssertTrue(ProfileCompiler.validationErrors(profile).isEmpty)
    }

    func testOwnBrewProfileJSONStillUsesLegacyParser() {
        let json = """
        {
          "name": "自家曲线",
          "brewTempC": 94,
          "roastTag": "深烘",
          "finishKind": "volume",
          "finishValue": 50,
          "stages": [
            {"label": "一段", "duration": 10, "priority": "pressure", "pressure": 5.0, "flow": 0, "waitAfter": 0},
            {"label": "二段", "duration": 15, "priority": "pressure", "pressure": 9.0, "flow": 0, "waitAfter": 0}
          ]
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertTrue(p.canImportCurves)
        let profile = p.candidates[0].profile
        XCTAssertEqual(profile.brewTempC, 94)
        XCTAssertEqual(profile.finishKind, .volume)
        XCTAssertEqual(profile.finishValue, 50.0)
        XCTAssertEqual(profile.stages[1].pressure, 9.0)
        XCTAssertFalse(profile.notes.contains("已兼容导入 OpenHOYI"))
    }
}
