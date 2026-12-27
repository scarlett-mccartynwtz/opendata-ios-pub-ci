import XCTest
@testable import OpenDATACore

final class NativeRecordingAndSafetyTests: XCTestCase {

    private func sampleRecording(mode: StagePriority = .flow) -> FreeCurveRecording {
        FreeCurveRecording.make(mode: mode, samples: [
            (t: 0.0, pressure: 9.0, flow: 2.0, volumeMl: 0, weightG: 0),
            (t: 0.1, pressure: 8.0, flow: 2.5, volumeMl: 2, weightG: 3),
            (t: 0.2, pressure: 7.0, flow: 2.8, volumeMl: 5, weightG: 8),
            (t: 0.5, pressure: 6.0, flow: 3.0, volumeMl: 12, weightG: 18)
        ])!
    }

    private func profileWithRecording(_ rec: FreeCurveRecording, kind: FinishKind = .weight, value: Double = 36) -> BrewProfile {
        BrewProfile(name: "无损手滑", notes: "", roastTag: "自定义", brewTempC: 92,
                    finishKind: kind, finishValue: value, autoLink: true,
                    stages: [BrewStage(label: "摘要", duration: 5, priority: rec.mode,
                                       pressure: rec.mode == .pressure ? 8 : 0, flow: rec.mode == .flow ? 3 : 0)],
                    recording: rec)
    }

    func testRecordingPlanWorkingSlotExactRegisters() throws {
        let p = profileWithRecording(sampleRecording(mode: .flow), kind: .weight, value: 36)
        XCTAssertTrue(ProfileCompiler.validationErrors(p).isEmpty)
        let plan = try ProfileCompiler.buildPlan(profile: p, isBinding: false, format: .packed)
        XCTAssertTrue(plan.usesRecordingTable)
        XCTAssertEqual(plan.commitCoil, 158)
        XCTAssertNil(plan.bindExtraWrite)

        // 8 banks at exact GeeFlow FV_MEMORY_REGIONS addresses, FC10 (usesSingleFunction=false)
        let bankWrites = Array(plan.writes.prefix(8))
        XCTAssertEqual(bankWrites.map { $0.address }, WDG.freeVarBankBases)
        for b in bankWrites {
            XCTAssertEqual(b.values.count, 64)
            XCTAssertFalse(b.usesSingleFunction)
        }

        // Control writes exact addresses, values and FC06/FC10 split
        func find(_ addr: Int) -> RegisterWrite? { plan.writes.first { $0.address == addr } }
        let r79 = try XCTUnwrap(find(79))
        XCTAssertEqual(r79.values, [0]) // weight -> 0
        XCTAssertFalse(r79.usesSingleFunction)

        let r87 = try XCTUnwrap(find(87))
        XCTAssertEqual(r87.values, [4])
        XCTAssertFalse(r87.usesSingleFunction)

        let r362 = try XCTUnwrap(find(362))
        XCTAssertEqual(r362.values, [1]) // flow mode -> 1
        XCTAssertTrue(r362.usesSingleFunction)

        let r358 = try XCTUnwrap(find(358))
        XCTAssertEqual(r358.values, [36])
        XCTAssertTrue(r358.usesSingleFunction)

        let r366 = try XCTUnwrap(find(366))
        XCTAssertEqual(r366.values, [1]) // autoLink
        XCTAssertTrue(r366.usesSingleFunction)

        let r356 = try XCTUnwrap(find(356))
        XCTAssertEqual(r356.values, [0x7f7f])
        XCTAssertFalse(r356.usesSingleFunction)

        // Total writes = 8 banks + 6 control words = 14, and all in readback
        XCTAssertEqual(plan.writes.count, 14)
        XCTAssertEqual(plan.readback.count, 14)

        // Exact 128-point tail-fill semantics from GeeFlow:
        // playbackPoints of 0ms & 500ms -> 2 points [pt0, last(pt1)].
        let pHalf1 = bankWrites[0].values // @760 pressure first half
        XCTAssertEqual(pHalf1[0], 90)
        XCTAssertEqual(pHalf1[1], 60)
        XCTAssertEqual(pHalf1[2], 60) // beyond points count -> last.pressure

        let flowHalf1 = bankWrites[6].values // @1500 flow first half
        XCTAssertEqual(flowHalf1[0], 20)
        XCTAssertEqual(flowHalf1[1], 30)
        XCTAssertEqual(flowHalf1[2], 30)

        let volHalf1 = bankWrites[2].values // @888 volume first half
        XCTAssertEqual(volHalf1[0], 0)
        XCTAssertEqual(volHalf1[1], 12)
        XCTAssertEqual(volHalf1[2], 0) // non-final tail cell -> 0 volume

        let volHalf2 = bankWrites[3].values // @952 volume second half (covers index 64...127)
        XCTAssertEqual(volHalf2[63], 12) // index 127 final cell -> last.volume

        let wHalf1 = bankWrites[4].values // @1016 weight first half
        XCTAssertEqual(wHalf1[0], 0)
        XCTAssertEqual(wHalf1[1], 18)
        XCTAssertEqual(wHalf1[2], 18) // non-final tail cell -> last.weight

        let wHalf2 = bankWrites[5].values // @1080 weight second half
        XCTAssertEqual(wHalf2[63], 36) // index 127 with weight finish -> targetInt 36
    }

    func testRecordingPlanVolumeFinishConditionAndBoundSlot() throws {
        let pVol = profileWithRecording(sampleRecording(mode: .pressure), kind: .volume, value: 80)
        let bound = try ProfileCompiler.buildPlan(profile: pVol, isBinding: true, format: .packed)

        XCTAssertEqual(bound.commitCoil, 159)
        let extra = try XCTUnwrap(bound.bindExtraWrite)
        XCTAssertEqual(extra.address, 30)
        XCTAssertEqual(extra.values, [1])
        XCTAssertFalse(extra.usesSingleFunction)

        // Bound slot must NOT touch unbound mode/control addresses, but MUST write offset+1
        let addrs = Set(bound.writes.map { $0.address })
        XCTAssertFalse(addrs.contains(79))
        XCTAssertFalse(addrs.contains(87))
        XCTAssertFalse(addrs.contains(362))
        XCTAssertFalse(addrs.contains(358))
        XCTAssertFalse(addrs.contains(366))

        func find(_ a: Int) -> RegisterWrite? { bound.writes.first { $0.address == a } }
        XCTAssertEqual(try XCTUnwrap(find(80)).values, [1]) // volume -> 1
        XCTAssertEqual(try XCTUnwrap(find(88)).values, [4]) // mode reg 88 = 4
        XCTAssertEqual(try XCTUnwrap(find(363)).values, [0]) // pressure mode -> 0
        XCTAssertEqual(try XCTUnwrap(find(359)).values, [80])
        XCTAssertEqual(try XCTUnwrap(find(356)).values, [0x7f7f]) // 356 NOT offset

        // Banks identical between bound and non-bound uploads
        let unbound = try ProfileCompiler.buildPlan(profile: pVol, isBinding: false, format: .legacy)
        XCTAssertEqual(Array(bound.writes.prefix(8)).map { $0.values },
                       Array(unbound.writes.prefix(8)).map { $0.values })
    }

    func testRecordingValidationBlocksBadTempAndFinish() {
        var badTemp = profileWithRecording(sampleRecording())
        badTemp.brewTempC = 110
        XCTAssertFalse(ProfileCompiler.validationErrors(badTemp).isEmpty)

        var badTarget = profileWithRecording(sampleRecording(), value: 0)
        badTarget.finishValue = 0
        XCTAssertFalse(ProfileCompiler.validationErrors(badTarget).isEmpty)

        let crazy = FreeCurveRecording(mode: .pressure, points: [
            FreeCurvePoint(tMs: 0, pressure: 15, flow: 2, volumeMl: 0, weightG: 0),
            FreeCurvePoint(tMs: 1000, pressure: 16, flow: 2, volumeMl: 10, weightG: 8)
        ])
        XCTAssertFalse(ProfileCompiler.validationErrors(profileWithRecording(crazy)).isEmpty)
    }

    func testResamplerNearestGridAndMaxCapacity() {
        let rec = FreeCurveRecording(mode: .pressure, points: [
            FreeCurvePoint(tMs: 0, pressure: 2, flow: 1),
            FreeCurvePoint(tMs: 120, pressure: 4, flow: 2),
            FreeCurvePoint(tMs: 700, pressure: 8, flow: 4),
            FreeCurvePoint(tMs: 1600, pressure: 9, flow: 5)
        ])
        let pts = FreeCurveResampler.playbackPoints(rec)
        XCTAssertEqual(pts.count, 4) // (1600/500).rounded()+1 = 4
        XCTAssertEqual(pts[0].pressure, 2) // t=0 -> 0ms point
        XCTAssertEqual(pts[1].pressure, 8) // t=500 -> nearest is 700 (dist 200) vs 120 (dist 380) -> 8
        XCTAssertEqual(pts[2].pressure, 8) // t=1000 -> nearest is 700 (dist 300) vs 1600 (dist 600) -> 8
        XCTAssertEqual(pts[3].pressure, 9) // last index always samples.last -> 9

        // 100s recording clamped to <=127 points by make(), playback never >127
        let longSamples = (0...400).map { idx in
            (t: Double(idx) * 0.25, pressure: 6.0, flow: 3.0, volumeMl: Double(idx), weightG: Double(idx))
        }
        let capped = FreeCurveRecording.make(mode: .pressure, samples: longSamples)
        XCTAssertNotNil(capped)
        let longPts = FreeCurveResampler.playbackPoints(capped!)
        XCTAssertLessThanOrEqual(longPts.count, 127)
    }

    func testLosslessBuilderAndShareCodecPreserveRecording() throws {
        var samples: [(t: Double, pressure: Double, flow: Double, volumeMl: Double, weightG: Double)] = []
        for i in 0..<80 {
            let t = Double(i) * 0.2
            samples.append((t: t, pressure: 6 + sin(t) * 3, flow: 2.5 + cos(t), volumeMl: t * 3, weightG: t * 2.8))
        }
        let rec = try XCTUnwrap(FreeCurveRecording.make(mode: .pressure, samples: samples))
        let p = try XCTUnwrap(FreeCurveLosslessBuilder.build(recording: rec, brewTempC: 94, name: "手滑无损测试"))
        XCTAssertTrue(p.usesRecordingCurve)
        XCTAssertTrue(ProfileCompiler.validationErrors(p).isEmpty)

        let data = try ProfileShareCodec.encode(p)
        let decoded = try ProfileShareCodec.decode(data)
        XCTAssertTrue(decoded.usesRecordingCurve)
        XCTAssertEqual(decoded.recording?.mode, .pressure)
        XCTAssertEqual(decoded.recording?.points.count, rec.points.count)
        XCTAssertTrue(ProfileCompiler.validationErrors(decoded).isEmpty)

        // targetPoint(at:) linear interpolation check
        if let firstT = p.recording?.points.first, let secondT = p.recording?.points.dropFirst().first {
            let midT = Double(firstT.tMs + secondT.tMs) / 2000.0
            let tp = p.targetPoint(at: midT)
            XCTAssertTrue(tp.active)
            XCTAssertEqual(tp.pressure, (firstT.pressure + secondT.pressure) / 2, accuracy: 0.01)
        }
    }

    func testDecodeSegmentedLegacyAndPackedRoundTrip() throws {
        let original = BrewProfile(name: "原曲线", brewTempC: 93, finishKind: .weight, finishValue: 36,
                                   autoLink: true,
                                   stages: [
                                       BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 6),
                                       BrewStage(label: "升流", duration: 8, priority: .flow, pressure: 0, flow: 4.5, waitAfter: 0),
                                       BrewStage(label: "恒压", duration: 15, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)
                                   ])
        for fmt in [ProfileFormat.legacy, .packed] {
            let plan = try ProfileCompiler.buildPlan(profile: original, isBinding: false, format: fmt)
            XCTAssertFalse(plan.usesRecordingTable)
            XCTAssertNil(plan.commitCoil)

            // Simulate machine memory map from RegisterWrite addresses
            var mem: [Int: Int] = [:]
            for w in plan.writes where !w.usesSingleFunction || w.address != WDG.profileModeRegister {
                for (idx, v) in w.values.enumerated() { mem[w.address + idx] = v }
            }
            let words = (0..<120).map { mem[WDG.profileWorkingBase + $0] ?? 0 }
            let decoded = try XCTUnwrap(ProfileCompiler.decodeWorkingProfile(
                words: words, modeValue: 2, format: fmt, name: "读回", isBinding: false))
            XCTAssertEqual(decoded.finishKind, .weight)
            XCTAssertEqual(Int(decoded.finishValue), 36)
            XCTAssertEqual(decoded.autoLink, true)
            XCTAssertEqual(decoded.stages.count, 3)
            XCTAssertEqual(decoded.stages[0].priority, .pressure)
            XCTAssertEqual(decoded.stages[0].pressure, 3.0, accuracy: 0.01)
            XCTAssertEqual(decoded.stages[0].waitAfter, 6)
            XCTAssertEqual(decoded.stages[1].priority, .flow)
            XCTAssertEqual(decoded.stages[1].flow, 4.5, accuracy: 0.01)
            XCTAssertEqual(decoded.stages[2].duration, 15)
            XCTAssertEqual(decoded.stages[2].pressure, 9.0, accuracy: 0.01)
        }
    }

    func testDecodeRecordingBanksRoundTrip() throws {
        let p = profileWithRecording(sampleRecording(mode: .flow), kind: .volume, value: 80)
        let plan = try ProfileCompiler.buildPlan(profile: p, isBinding: false, format: .packed)
        var banks: [Int: [Int]] = [:]
        var params: [Int: Int] = [87: 4]
        for w in plan.writes {
            if WDG.freeVarBankBases.contains(w.address) {
                banks[w.address] = w.values
            } else {
                params[w.address] = w.values.first
            }
        }
        let decoded = try XCTUnwrap(ProfileCompiler.decodeWorkingProfile(
            words: [], modeValue: 4, format: .packed, name: "机身原生曲线",
            isBinding: false, banks: banks, paramRegs: params))
        XCTAssertTrue(decoded.usesRecordingCurve)
        XCTAssertEqual(decoded.recording?.mode, .flow)
        XCTAssertEqual(decoded.finishKind, .volume)
        XCTAssertEqual(Int(decoded.finishValue), 80)
        XCTAssertEqual(decoded.autoLink, true)
        let tp0 = decoded.targetPoint(at: 0)
        XCTAssertEqual(tp0.pressure, 9.0, accuracy: 0.05)
        XCTAssertEqual(tp0.flow, 2.0, accuracy: 0.05)
        let tp500 = decoded.targetPoint(at: 0.5)
        XCTAssertEqual(tp500.pressure, 6.0, accuracy: 0.05)
        XCTAssertEqual(tp500.flow, 3.0, accuracy: 0.05)
        // Also verify volume & weight banks are joined from their own pairs (not pressure/flow slots)
        XCTAssertEqual(decoded.recording?.points.first?.volumeMl ?? -1, 0, accuracy: 0.05)
        XCTAssertEqual(decoded.recording?.points.first?.weightG ?? -1, 0, accuracy: 0.05)
        let p1 = decoded.recording?.points[1]
        XCTAssertEqual(p1?.volumeMl ?? -1, 12, accuracy: 0.05)
        XCTAssertEqual(p1?.weightG ?? -1, 18, accuracy: 0.05)
    }

    func testSwitchBlockerSafetyGate() {
        // Missing water / fault code blocks takeover & dimension switch
        XCTAssertNotNil(FreehandLiveLogic.switchBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .freeVariable,
            effectiveErrorCode: 1, brewBoilerEnabled: true, isTransitioning: false))
        XCTAssertNotNil(FreehandLiveLogic.switchBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .profile,
            effectiveErrorCode: 2, brewBoilerEnabled: true, isTransitioning: false))
        // Supply mode (effectiveErrorCode normalized to 0 for 1/8) allows free dimension switch
        XCTAssertNil(FreehandLiveLogic.switchBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .freeVariable,
            effectiveErrorCode: 0, brewBoilerEnabled: true, isTransitioning: false))

        // Cleaning / waterFlow / transitioning states are blocked
        for st in [MachineRunStatus.cleaning, .waterFlow, .unknown] {
            XCTAssertNotNil(FreehandLiveLogic.switchBlockerReason(
                isConnected: true, isMockMode: false, isReady: true, status: st,
                effectiveErrorCode: 0, brewBoilerEnabled: true, isTransitioning: false))
        }
        XCTAssertNotNil(FreehandLiveLogic.switchBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .profile,
            effectiveErrorCode: 0, brewBoilerEnabled: true, isTransitioning: true))

        // Running profile/manual/freeVariable takeover allowed when boiler on and healthy
        for st in [MachineRunStatus.profile, .manual, .freeVariable] {
            XCTAssertNil(FreehandLiveLogic.switchBlockerReason(
                isConnected: true, isMockMode: false, isReady: true, status: st,
                effectiveErrorCode: 0, brewBoilerEnabled: true, isTransitioning: false))
        }
    }
}
