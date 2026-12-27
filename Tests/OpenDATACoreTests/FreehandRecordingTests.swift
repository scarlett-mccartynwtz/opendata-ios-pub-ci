import XCTest
@testable import OpenDATACore

final class FreehandRecordingTests: XCTestCase {
    func testTooFewSamplesReturnsNil() {
        let tiny = (0..<4).map { FreehandSample(t: Double($0) * 0.5, pressure: 6.0, flow: 2.0) }
        XCTAssertNil(FreehandRecordingCompressor.compress(samples: tiny, mode: .pressure, brewTempC: 93, name: "短"))
    }

    func testPressureStepsCompressAndMergePlateau() {
        var samples: [FreehandSample] = []
        for i in 0..<64 {
            let t = Double(i) * 0.5
            let p: Double = t < 1.5 ? 0.1 : (t < 16 ? 6.0 + (i % 2 == 0 ? 0.05 : -0.05) : 9.0)
            samples.append(FreehandSample(t: t, pressure: p, flow: 2.4))
        }
        let profile = FreehandRecordingCompressor.compress(samples: samples, mode: .pressure, brewTempC: 93, name: "录制阶梯")
        XCTAssertNotNil(profile)
        guard let p = profile else { return }
        XCTAssertTrue(p.stages.count >= 1 && p.stages.count <= 4)
        XCTAssertTrue(p.stages.allSatisfy { $0.duration >= 1 && $0.pressure >= 0.5 && $0.pressure <= 12.0 })
        XCTAssertTrue(p.stages.allSatisfy { $0.priority == .pressure })
        XCTAssertGreaterThanOrEqual(p.finishValue, 30)
        XCTAssertEqual(p.brewTempC, 93)
    }

    func testFlowModeClampsToPumpRange() {
        var samples: [FreehandSample] = []
        for i in 0..<40 {
            let t = Double(i) * 0.5
            samples.append(FreehandSample(t: t, pressure: 8.0, flow: t < 10 ? 3.5 : 20.0))
        }
        let profile = FreehandRecordingCompressor.compress(samples: samples, mode: .flow, brewTempC: 94, name: "变流录制")
        XCTAssertNotNil(profile)
        guard let p = profile else { return }
        XCTAssertTrue(p.stages.allSatisfy { $0.flow >= 0.5 && $0.flow <= 12.0 && $0.flow > 0 })
    }
}
