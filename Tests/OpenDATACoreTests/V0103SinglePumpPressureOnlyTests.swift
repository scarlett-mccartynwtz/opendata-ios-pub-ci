import XCTest
@testable import OpenDATACore

final class V0103SinglePumpPressureOnlyTests: XCTestCase {
    func testCapabilitiesFlowGateByModel() {
        XCTAssertFalse(WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 220).supportsFlowControl)
        XCTAssertTrue(WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 220).supportsFlowControl)
        XCTAssertTrue(WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18706).supportsFlowControl)
    }

    func testVisibleProfilesKeepsOnlyPressureWhenFlowUnsupported() {
        let presets = BrewProfile.presets
        XCTAssertGreaterThan(presets.count, 4)
        let brVisible = SinglePumpVisibilityPolicy.visibleProfiles(presets, supportsFlowControl: false)
        let baVisible = SinglePumpVisibilityPolicy.visibleProfiles(presets, supportsFlowControl: true)

        XCTAssertEqual(baVisible.count, presets.count)
        XCTAssertFalse(brVisible.isEmpty)
        XCTAssertLessThan(brVisible.count, presets.count)
        XCTAssertTrue(presets.contains(where: { $0.stages.contains(where: { $0.priority == .flow }) }))
        XCTAssertFalse(brVisible.contains(where: { $0.stages.contains(where: { $0.priority == .flow }) }))
        XCTAssertFalse(brVisible.contains(where: { $0.name.contains("Bloom 变流") }))
        XCTAssertEqual(presets.count, BrewProfile.presets.count)
    }

    func testPressureOnlyPredicateMatchesBRHardBlocker() {
        let br = WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 220)
        var samples: [BrewProfile] = Array(BrewProfile.presets)

        let pressureRecording = FreeCurveRecording(mode: .pressure, points: [
            FreeCurvePoint(tMs: 0, pressure: 3, flow: 2, volumeMl: 0, weightG: 0),
            FreeCurvePoint(tMs: 500, pressure: 8, flow: 3, volumeMl: 10, weightG: 5)
        ])
        let flowRecording = FreeCurveRecording(mode: .flow, points: pressureRecording.points)
        let recP = BrewProfile(name: "压力手滑", stages: [BrewStage(label: "a", duration: 10, priority: .pressure, pressure: 8)], recording: pressureRecording)
        let recF = BrewProfile(name: "流量手滑", stages: [BrewStage(label: "a", duration: 10, priority: .pressure, pressure: 8)], recording: flowRecording)
        samples.append(contentsOf: [recP, recF])

        samples.append(BrewProfile(name: "机器SEQ", stages: [BrewStage(label: "1", duration: 10, priority: .pressure, pressure: 5, targetWaterMl: 30)], isPourOverSeq: true, pourOverMode: "machine"))
        samples.append(BrewProfile(name: "壶冲引导SEQ", stages: [BrewStage(label: "1", duration: 10, priority: .pressure, pressure: 5, targetWaterMl: 30)], isPourOverSeq: true, pourOverMode: "guide"))
        samples.append(BrewProfile(name: "含流量段混合", stages: [
            BrewStage(label: "1", duration: 10, priority: .pressure, pressure: 9, flow: 3.5),
            BrewStage(label: "2", duration: 10, priority: .flow, pressure: 9, flow: 3.0)
        ]))

        for p in samples {
            XCTAssertEqual(SinglePumpVisibilityPolicy.isPressureOnlyProfile(p), br.profileBlocker(p) == nil, "Mismatch for \(p.name)")
        }
    }

    func testPressureOnlyDraftNormalizesCopyWithoutMutatingSource() {
        let rec = FreeCurveRecording(mode: .flow, points: [
            FreeCurvePoint(tMs: 0, pressure: 3, flow: 2, volumeMl: 0, weightG: 0),
            FreeCurvePoint(tMs: 500, pressure: 8, flow: 3, volumeMl: 10, weightG: 5)
        ])
        let src = BrewProfile(name: "混合曲线", stages: [
            BrewStage(label: "预浸流量", duration: 8, priority: .flow, pressure: 0, flow: 3.5),
            BrewStage(label: "压力段", duration: 15, priority: .pressure, pressure: 9.0, flow: 4.0),
            BrewStage(label: "超压流量段", duration: 10, priority: .flow, pressure: 20.0, flow: 5.0)
        ], recording: rec, isPourOverSeq: true, pourOverMode: "machine")
        let snapshot = src
        let out = SinglePumpVisibilityPolicy.pressureOnlyDraft(src)

        XCTAssertEqual(src, snapshot, "源对象（用户曲线库副本）绝不能被原地修改")
        XCTAssertEqual(out.stages.count, 3)
        for st in out.stages {
            XCTAssertEqual(st.priority, .pressure)
            XCTAssertEqual(st.flow, 0)
            XCTAssertGreaterThanOrEqual(st.pressure, 0.5)
            XCTAssertLessThanOrEqual(st.pressure, 10.5)
            XCTAssertNil(st.activeLimitValue)
        }
        XCTAssertEqual(out.stages[0].pressure, 6.0)
        XCTAssertEqual(out.stages[1].pressure, 9.0)
        XCTAssertEqual(out.stages[2].pressure, 10.5)
        XCTAssertNil(out.recording)
        XCTAssertEqual(out.pourOverMode, "guide")
        XCTAssertNil(WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 220).profileBlocker(out))
    }
}
