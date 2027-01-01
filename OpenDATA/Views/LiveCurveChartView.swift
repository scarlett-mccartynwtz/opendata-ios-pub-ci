// Live multi-metric curve chart ported 1:1 in logic from OpenHOYI ExtractionOverlayView.kt,
// FourMetricChartProjection.kt, FixedChartAxes.kt & LiveEndpointLabelLayer (GPL-2.0-only),
// adapted to DATA-S physical units (pressure bar, flow mL/s, pump water mL, temp °C, yield g).
// Official DATA manual rule: dashed line = target curve, solid line = actual measured curve.
import SwiftUI
import Foundation
import OpenDATACore

enum CurveMetric: String, CaseIterable, Identifiable {
    case pressure
    case water
    case flow
    case temperature
    case yield
    case pumpFlow

    var id: String { rawValue }

    /// Order used by OpenHOYI selectableLiveMetrics (pressure, water, flow, temperature, yield).
    static let ordered: [CurveMetric] = [.pressure, .water, .flow, .temperature, .yield]
    static let defaultVisible: Set<CurveMetric> = [.pressure, .water, .flow, .temperature, .yield]

    var title: String {
        switch self {
        case .pressure: return "压力"
        case .water: return "累计注水"
        case .flow: return "流量"
        case .temperature: return "温度"
        case .yield: return "秤重"
        case .pumpFlow: return "泵水流"
        }
    }

    var unit: String {
        switch self {
        case .pressure: return "bar"
        case .water: return "mL"
        case .flow: return "mL/s"
        case .temperature: return "°C"
        case .yield: return "g"
        case .pumpFlow: return "mL/s"
        }
    }

    func color(_ scheme: ColorScheme) -> Color {
        switch self {
        case .pressure: return Color(hex: scheme == .dark ? 0x6EA8FF : 0x1F6FD6)
        case .water: return Color(hex: scheme == .dark ? 0xA89BFF : 0x6D5BD0)
        case .flow: return Color(hex: scheme == .dark ? 0x4CD8A7 : 0x0D9468)
        case .temperature: return Color(hex: scheme == .dark ? 0xF6B655 : 0xD97706)
        case .yield: return Color(hex: scheme == .dark ? 0xF485B1 : 0xB83B6E)
        case .pumpFlow: return Color(hex: scheme == .dark ? 0x38BDF8 : 0x0891B2)
        }
    }

    /// Fixed axis bounds from OpenHOYI FixedChartAxes (flow adapted to mL/s max 8).
    var fixedRange: (Double, Double, Double) {
        switch self {
        case .pressure: return (0, 15, 3)
        case .water: return (0, 100, 20)
        case .flow: return (0, 8, 2)
        case .temperature: return (80, 100, 5)
        case .yield: return (0, 60, 10)
        case .pumpFlow: return (0, 8, 2)
        }
    }

    var initialBounds: (Double, Double) {
        switch self {
        case .pressure: return (0, 10)
        case .water: return (0, 40)
        case .flow: return (0, 6)
        case .temperature: return (85, 98)
        case .yield: return (0, 40)
        case .pumpFlow: return (0, 6)
        }
    }

    var anchorZero: Bool { self != .temperature }
}

struct AxisScale {
    var low: Double
    var high: Double
    var ticks: [Double]
}

enum CurveScaleMath {
    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0, raw.isFinite else { return 1 }
        let pow10 = Foundation.pow(10.0, floor(log10(raw)))
        let n = raw / pow10
        let m: Double
        if n <= 1 { m = 1 } else if n <= 2 { m = 2 } else if n <= 2.5 { m = 2.5 } else if n <= 5 { m = 5 } else { m = 10 }
        return m * pow10
    }

    static func axis(for metric: CurveMetric, observed: [Double], fixed: Bool) -> AxisScale {
        var lo: Double? = nil
        var hi: Double? = nil
        for v in observed where v.isFinite {
            if lo == nil || v < lo! { lo = v }
            if hi == nil || v > hi! { hi = v }
        }
        return axis(for: metric, minV: lo, maxV: hi, fixed: fixed)
    }

    static func axis(for metric: CurveMetric, minV: Double?, maxV: Double?, fixed: Bool) -> AxisScale {
        if fixed {
            let (lo, hi, st) = metric.fixedRange
            return AxisScale(low: lo, high: hi, ticks: makeTicks(lo: lo, hi: hi, step: st))
        }
        let initB = metric.initialBounds
        guard let vmax = maxV, let vmin = minV else {
            let step = niceStep((initB.1 - initB.0) / 4)
            return AxisScale(low: initB.0, high: initB.1, ticks: makeTicks(lo: initB.0, hi: initB.1, step: step))
        }
        if metric.anchorZero {
            var hi = max(initB.1, vmax * 1.2)
            hi = max(hi, metric.initialBounds.1)
            let step = niceStep(hi / 4)
            hi = ceil(hi / step) * step
            if hi < step * 2 { hi = step * 2 }
            return AxisScale(low: 0, high: hi, ticks: makeTicks(lo: 0, hi: hi, step: step))
        } else {
            var lo = min(initB.0, vmin - 2)
            var hi = max(initB.1, vmax + 2)
            if hi - lo < 8 { hi = lo + 8 }
            let step = niceStep((hi - lo) / 4)
            lo = floor(lo / step) * step
            hi = ceil(hi / step) * step
            if hi <= lo { hi = lo + step }
            return AxisScale(low: lo, high: hi, ticks: makeTicks(lo: lo, hi: hi, step: step))
        }
    }

    private static func makeTicks(lo: Double, hi: Double, step: Double) -> [Double] {
        guard step > 0, hi > lo else { return [lo, hi] }
        var out: [Double] = []
        var v = ceil(lo / step - 1e-9) * step
        var guardCount = 0
        while v <= hi + 1e-6 && guardCount < 24 {
            out.append((v * 100).rounded() / 100)
            v += step
            guardCount += 1
        }
        return out
    }

    static func formatTick(_ v: Double, stepLikeRange: Double) -> String {
        // 非整数刻度（如压力 0~10 均分 5 格时的 2.5 / 7.5）始终保留一位小数，避免四舍五入成 3 / 8 误导用户以为刻度线画歪
        let r = (v * 10).rounded() / 10
        if abs(r - r.rounded()) < 0.01 { return "\(Int(r.rounded()))" }
        return String(format: "%.1f", r)
    }
}

struct StageTargetSegment {
    var start: Double
    var end: Double
    var pressure: Double? // non-nil only for pressure-priority stages (主目标压力)
    var flow: Double?     // non-nil only for flow-priority stages (主目标流量)
    var isWait: Bool
    var label: String
    var limitPressure: Double? = nil // 定流限压时的压力上限目标
    var limitFlow: Double? = nil     // 定压限流时的流量上限目标
    var startPressure: Double? = nil // 非 nil 时本段压力从 startPressure 线性变化到 pressure（压力斜坡）
}

struct LiveCurveChartView: View {
    var profile: BrewProfile? = nil
    var samples: [BrewSample] = []
    var visibleMetrics: Set<CurveMetric> = CurveMetric.defaultVisible
    @Binding var focusMetric: CurveMetric
    var showTargets: Bool = true
    var showStageLabels: Bool = true
    var showEndpointLabels: Bool = true
    var fixedAxes: Bool = false
    var initialTimeSeconds: Double = 40
    var referenceSamples: [BrewSample] = []
    /// 流速显示单位标签：连秤 g/s，无秤 mL/s（仅标签展示，不改变流量数值）。
    var flowUnitLabel: String = "mL/s"
    var curveSmoothingEnabled: Bool = true
    var height: CGFloat = 260

    @Environment(\.colorScheme) private var scheme
    @State private var inspectTime: Double? = nil

    private var baselineVolume: Double {
        samples.first?.volume ?? 0
    }

    private func unitText(for m: CurveMetric) -> String {
        m == .flow ? flowUnitLabel : m.unit
    }

    private func value(of metric: CurveMetric, sample s: BrewSample, baseVol: Double) -> Double {
        switch metric {
        case .pressure: return s.pressure
        case .water: return max(0, s.volume - baseVol)
        case .flow: return max(0, s.flow)
        case .pumpFlow: return max(0, s.pumpFlow ?? s.flow)
        case .temperature: return s.temp
        case .yield: return max(0, s.weight)
        }
    }

    private func targetWaterEstimate(for st: BrewStage) -> Double {
        if st.priority == .flow { return st.flow * st.timelineDurationS }
        // rough estimate for pressure stages: 0.55 mL/s per bar above 2 bar capped at 3.8 mL/s
        let estFlow = min(3.8, max(0.8, (st.pressure - 1.5) * 0.42))
        return estFlow * st.timelineDurationS
    }

    private func stageSegments(_ p: BrewProfile?) -> [StageTargetSegment] {
        guard let p, !p.usesRecordingCurve else { return [] }
        var out: [StageTargetSegment] = []
        var cursor = 0.0
        for (idx, st) in p.stages.enumerated() {
            let d = st.timelineDurationS
            let isFlow = st.priority == .flow
            let baseLabel: String
            if isFlow {
                let w = targetWaterEstimate(for: st)
                baseLabel = String(format: "#%d %.1f mL/s · %dmL", idx + 1, st.flow, Int(w.rounded()))
            } else if st.effectivePressureRampEnabled {
                baseLabel = String(format: "#%d %.1f→%.1f bar", idx + 1, st.effectivePressureRampStartBar, st.pressure)
            } else {
                baseLabel = String(format: "#%d %.1f bar", idx + 1, st.pressure)
            }
            let mainLabel: String
            if st.duration <= 0, let sw = st.effectiveStageWeightG {
                mainLabel = "\(baseLabel) · \(Int(sw))g"
            } else {
                mainLabel = baseLabel
            }
            out.append(StageTargetSegment(
                start: cursor, end: cursor + d,
                pressure: isFlow ? nil : st.pressure,
                flow: isFlow ? st.flow : nil,
                isWait: false,
                label: mainLabel,
                limitPressure: (isFlow && st.pressure >= DualCurveRouter.minimumLimitValue) ? st.pressure : nil,
                limitFlow: (!isFlow && st.flow >= DualCurveRouter.minimumLimitValue) ? st.flow : nil,
                startPressure: st.effectivePressureRampEnabled ? st.effectivePressureRampStartBar : nil
            ))
            cursor += d
            if idx < p.stages.count - 1 && st.waitAfter > 0 {
                let w = Double(st.waitAfter)
                out.append(StageTargetSegment(start: cursor, end: cursor + w, pressure: 0, flow: 0, isWait: true, label: "浸泡 \(Int(w))s"))
                cursor += w
            }
        }
        return out
    }

    /// 零临时数组的轴范围计算：单次遍历直接求 min/max，避免原来每次 axisScale 都做 map+filter+max+min 多次数组分配。
    private func axisScale(for metric: CurveMetric) -> AxisScale {
        let baseVol = baselineVolume
        var vmin: Double? = nil
        var vmax: Double? = nil
        func feed(_ v: Double) {
            guard v.isFinite else { return }
            if vmin == nil || v < vmin! { vmin = v }
            if vmax == nil || v > vmax! { vmax = v }
        }
        // 泵水流与流量同时可见时共用同一流量刻度轴
        if (metric == .flow || metric == .pumpFlow), visibleMetrics.contains(.flow), visibleMetrics.contains(.pumpFlow) {
            for s in samples {
                feed(Double(max(0, s.flow)))
                feed(Double(max(0, s.pumpFlow ?? s.flow)))
            }
            if showTargets, let p = profile {
                let mf1 = p.stages.map { $0.flow }.max() ?? 0
                let mf2 = p.recording?.points.map { $0.flow }.max() ?? 0
                feed(max(mf1, mf2))
            }
            return CurveScaleMath.axis(for: .flow, minV: vmin, maxV: vmax, fixed: fixedAxes)
        }
        for s in samples {
            feed(value(of: metric, sample: s, baseVol: baseVol))
        }
        if showTargets, let p = profile {
            switch metric {
            case .pressure:
                for st in p.stages {
                    feed(Double(st.pressure))
                    if st.effectivePressureRampEnabled { feed(Double(st.effectivePressureRampStartBar)) }
                }
                if let pts = p.recording?.points {
                    for pt in pts { feed(Double(pt.pressure)) }
                }
            case .flow, .pumpFlow:
                for st in p.stages { feed(Double(st.flow)) }
                if let pts = p.recording?.points {
                    for pt in pts { feed(Double(pt.flow)) }
                }
            case .temperature:
                feed(Double(p.brewTempC))
            default: break
            }
        }
        return CurveScaleMath.axis(for: metric, minV: vmin, maxV: vmax, fixed: fixedAxes)
    }

    private func valueY(_ val: Double, axis: AxisScale, top: CGFloat, ph: CGFloat) -> CGFloat {
        let span = max(0.0001, axis.high - axis.low)
        let frac = min(1.0, max(0.0, (val - axis.low) / span))
        return top + ph * CGFloat(1.0 - frac)
    }

    private var displayMetrics: [CurveMetric] {
        var list = CurveMetric.ordered.filter { visibleMetrics.contains($0) }
        if visibleMetrics.contains(.pumpFlow) { list.append(.pumpFlow) }
        return list
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let visList = displayMetrics

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    drawChart(ctx: &ctx, width: w, height: h, visList: visList)
                }
                .frame(width: w, height: h)

                if let it = inspectTime, !samples.isEmpty {
                    inspectOverlay(time: it, visList: visList, width: w)
                }
            }
        }
        .frame(height: height)
        .background(scheme == .dark ? Color(hex: 0x0B0B0D) : Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            // 修复小屏手机「曲线区域滑动滑不动页面、只能拉开曲线区才能下拉到手滑操作面」：
            // 普通竖向/横向滑动直接交还外层 ScrollView，仅「长按 0.22s 后拖动」激活十字线读数（激活时轻震动提示）。
            LongPressGesture(minimumDuration: 0.22)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    guard case .second(true, let drag?) = value else { return }
                    if !inspectHapticArmed {
                        inspectHapticArmed = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    guard !samples.isEmpty else { return }
                    let leftPad: CGFloat = 38
                    let rightPad: CGFloat = rightAxisWidth(visibleCount)
                    let pw = max(10, inspectViewWidth - leftPad - rightPad)
                    let tMax = maxTimeAxis()
                    let frac = Double(min(1, max(0, (drag.location.x - leftPad) / pw)))
                    let targetT = frac * tMax
                    var best: BrewSample = samples[0]
                    var bestDiff = abs(best.time - targetT)
                    for sampleItem in samples {
                        let d = abs(sampleItem.time - targetT)
                        if d < bestDiff { best = sampleItem; bestDiff = d }
                    }
                    inspectTime = best.time
                }
                .onEnded { _ in
                    inspectHapticArmed = false
                    inspectTime = nil
                }
        )
        .overlay(
            GeometryReader { g in
                Color.clear
                    .onAppear { inspectViewWidth = g.size.width }
                    .onChange(of: g.size.width) { nw in inspectViewWidth = nw }
            }
            .allowsHitTesting(false)
        )
    }

    @State private var inspectViewWidth: CGFloat = 600
    @State private var inspectHapticArmed: Bool = false
    private var visibleCount: Int { CurveMetric.ordered.filter { visibleMetrics.contains($0) }.count }

    private func rightAxisWidth(_ count: Int) -> CGFloat {
        return count >= 4 ? 74 : (count >= 1 ? 68 : 20)
    }

    private func maxTimeAxis() -> Double {
        let sampleMax = samples.last?.time ?? 0
        let profMax = (showTargets ? (profile.map { $0.plannedWallDuration } ?? 0) : 0)
        return max(10, max(initialTimeSeconds, max(sampleMax * 1.06, profMax > 0 && samples.isEmpty ? profMax * 1.06 : sampleMax)))
    }

    private func drawChart(ctx: inout GraphicsContext, width w: CGFloat, height h: CGFloat, visList: [CurveMetric]) {

        // 单帧坐标轴缓存：整次绘制只算一次刻度轴，网格/目标线/实测线/末端标签全部复用，杜绝一帧十几次重复扫描
        let _axisKeys = Set(Array(visibleMetrics) + [focusMetric, .pressure, .flow, .pumpFlow])
        let _axesCache: [CurveMetric: AxisScale] = Dictionary(uniqueKeysWithValues: _axisKeys.map { ($0, axisScale(for: $0)) })
        func axisScaleCached(for m: CurveMetric) -> AxisScale { _axesCache[m] ?? axisScale(for: m) }
        let leftPad: CGFloat = 38
        let rightPad: CGFloat = rightAxisWidth(visList.count)
        let topPad: CGFloat = 16
        let bottomPad: CGFloat = 24
        let pw = max(10, w - leftPad - rightPad)
        let ph = max(10, h - topPad - bottomPad)
        let tMax = maxTimeAxis()

        func xOf(_ t: Double) -> CGFloat { leftPad + pw * CGFloat(min(1.0, max(0.0, t / tMax))) }

        // Grid & focus axis ticks (left axis)
        let focusAxis = axisScaleCached(for: focusMetric)
        let gridColor = Theme.chartGrid.opacity(scheme == .dark ? 0.75 : 1.0)
        for tick in focusAxis.ticks {
            let y = valueY(tick, axis: focusAxis, top: topPad, ph: ph)
            var line = Path()
            line.move(to: CGPoint(x: leftPad, y: y))
            line.addLine(to: CGPoint(x: leftPad + pw, y: y))
            ctx.stroke(line, with: .color(gridColor), lineWidth: 0.8)
            let lbl = CurveScaleMath.formatTick(tick, stepLikeRange: focusAxis.high - focusAxis.low)
            ctx.draw(ctx.resolve(Text(lbl).font(.system(size: 9).monospacedDigit()).foregroundColor(focusMetric.color(scheme).opacity(0.9))),
                     at: CGPoint(x: leftPad - 19, y: y))
        }
        // Left axis caption
        ctx.draw(ctx.resolve(Text("\(focusMetric.title) \(unitText(for: focusMetric))").font(.system(size: 9, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))),
                 at: CGPoint(x: leftPad + 32, y: 7))

        // Bottom time axis ticks
        for frac in [0.0, 0.25, 0.5, 0.75] {
            let t = tMax * frac
            let tx = xOf(t)
            var tickLine = Path()
            tickLine.move(to: CGPoint(x: tx, y: topPad + ph))
            tickLine.addLine(to: CGPoint(x: tx, y: topPad + ph + 4))
            ctx.stroke(tickLine, with: .color(Theme.chartAxis.opacity(0.5)), lineWidth: 1)
            ctx.draw(ctx.resolve(Text("\(Int(t.rounded()))s").font(.system(size: 9)).foregroundColor(Theme.chartAxis)),
                     at: CGPoint(x: tx, y: h - 10))
        }
        ctx.draw(ctx.resolve(Text(String(format: "%.1f s", samples.last?.time ?? tMax)).font(.system(size: 9, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))),
                 at: CGPoint(x: leftPad + pw - 16, y: h - 10))

        let segs = stageSegments(showTargets ? profile : nil)

        // Native lossless recording: draw continuous interpolated target curves instead of stage steps
        if showTargets, let p = profile, p.usesRecordingCurve, let rec = p.recording, !rec.points.isEmpty {
            let pAxis = axisScaleCached(for: .pressure)
            let fAxis = axisScaleCached(for: .flow)
            var pPath = Path()
            var fPath = Path()
            for (i, pt) in rec.points.enumerated() {
                let x = xOf(Double(pt.tMs) / 1000.0)
                let py = valueY(pt.pressure, axis: pAxis, top: topPad, ph: ph)
                let fy = valueY(pt.flow, axis: fAxis, top: topPad, ph: ph)
                if i == 0 {
                    pPath.move(to: CGPoint(x: x, y: py))
                    fPath.move(to: CGPoint(x: x, y: fy))
                } else {
                    pPath.addLine(to: CGPoint(x: x, y: py))
                    fPath.addLine(to: CGPoint(x: x, y: fy))
                }
            }
            let dashStyle = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [5, 3])
            if visibleMetrics.contains(.pressure) {
                ctx.stroke(pPath, with: .color(CurveMetric.pressure.color(scheme)), style: dashStyle)
            }
            if visibleMetrics.contains(.flow) {
                ctx.stroke(fPath, with: .color(CurveMetric.flow.color(scheme)), style: dashStyle)
            }
        } else if showTargets, !segs.isEmpty {
            let pAxis = axisScaleCached(for: .pressure)
            let fAxis = axisScaleCached(for: .flow)
            var pPath = Path()
            var fPath = Path()
            var lpPath = Path()
            var lfPath = Path()
            var lastPX: CGFloat? = nil
            var lastFX: CGFloat? = nil
            var lastLPX: CGFloat? = nil
            var lastLFX: CGFloat? = nil
            for seg in segs {
                let x0 = xOf(seg.start)
                let x1 = xOf(seg.end)
                if let pv = seg.pressure {
                    let y0 = valueY(seg.startPressure ?? pv, axis: pAxis, top: topPad, ph: ph)
                    let y = valueY(pv, axis: pAxis, top: topPad, ph: ph)
                    if let px = lastPX, abs(px - x0) < 0.5 {
                        pPath.addLine(to: CGPoint(x: x0, y: y0))
                    } else {
                        pPath.move(to: CGPoint(x: x0, y: y0))
                    }
                    pPath.addLine(to: CGPoint(x: x1, y: y))
                    lastPX = x1
                } else {
                    lastPX = nil
                }
                if let fv = seg.flow {
                    let y = valueY(fv, axis: fAxis, top: topPad, ph: ph)
                    if let fx = lastFX, abs(fx - x0) < 0.5 {
                        fPath.addLine(to: CGPoint(x: x0, y: y))
                    } else {
                        fPath.move(to: CGPoint(x: x0, y: y))
                    }
                    fPath.addLine(to: CGPoint(x: x1, y: y))
                    lastFX = x1
                } else {
                    lastFX = nil
                }
                if let lpv = seg.limitPressure {
                    let y = valueY(lpv, axis: pAxis, top: topPad, ph: ph)
                    if let px = lastLPX, abs(px - x0) < 0.5 {
                        lpPath.addLine(to: CGPoint(x: x0, y: y))
                    } else {
                        lpPath.move(to: CGPoint(x: x0, y: y))
                    }
                    lpPath.addLine(to: CGPoint(x: x1, y: y))
                    lastLPX = x1
                } else {
                    lastLPX = nil
                }
                if let lfv = seg.limitFlow {
                    let y = valueY(lfv, axis: fAxis, top: topPad, ph: ph)
                    if let fx = lastLFX, abs(fx - x0) < 0.5 {
                        lfPath.addLine(to: CGPoint(x: x0, y: y))
                    } else {
                        lfPath.move(to: CGPoint(x: x0, y: y))
                    }
                    lfPath.addLine(to: CGPoint(x: x1, y: y))
                    lastLFX = x1
                } else {
                    lastLFX = nil
                }
            }
            let dashStyle = StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [5, 4])
            if visibleMetrics.contains(.pressure) {
                ctx.stroke(pPath, with: .color(CurveMetric.pressure.color(scheme).opacity(0.65)), style: dashStyle)
            }
            if visibleMetrics.contains(.flow) {
                ctx.stroke(fPath, with: .color(CurveMetric.flow.color(scheme).opacity(0.7)), style: dashStyle)
            }
            // 限幅上限目标线：同色短点线（与主目标长虚线区分，色盲也能靠线型分辨）
            let dotStyle = StrokeStyle(lineWidth: 2.0, lineCap: .round, dash: [2.2, 2.8])
            if visibleMetrics.contains(.pressure) {
                ctx.stroke(lpPath, with: .color(CurveMetric.pressure.color(scheme).opacity(0.92)), style: dotStyle)
            }
            if visibleMetrics.contains(.flow) {
                ctx.stroke(lfPath, with: .color(CurveMetric.flow.color(scheme).opacity(0.92)), style: dotStyle)
            }

            // Stage labels (# mL/s · mL / bar) along stage segments
            if showStageLabels {
                for seg in segs where !seg.isWait {
                    let midX = xOf((seg.start + seg.end) / 2)
                    let segW = xOf(seg.end) - xOf(seg.start)
                    guard segW > 28 else { continue }
                    let anchorY: CGFloat
                    let col: Color
                    if let fv = seg.flow, visibleMetrics.contains(.flow) {
                        anchorY = valueY(fv, axis: fAxis, top: topPad, ph: ph) - 12
                        col = CurveMetric.flow.color(scheme)
                    } else if let pv = seg.pressure, visibleMetrics.contains(.pressure) {
                        anchorY = valueY(pv, axis: pAxis, top: topPad, ph: ph) - 12
                        col = CurveMetric.pressure.color(scheme)
                    } else { continue }
                    let clampedY = max(topPad + 8, min(topPad + ph - 8, anchorY))
                    let textView = Text(seg.label).font(.system(size: 9, weight: .medium)).foregroundColor(col)
                    ctx.draw(ctx.resolve(textView), at: CGPoint(x: min(xOf(tMax) - 40, max(leftPad + 36, midX)), y: clampedY))
                }
            }
        }

        // Reference history curves (grey thin lines)
        if !referenceSamples.isEmpty {
            for metric in visList where metric == .pressure || metric == .flow {
                let ax = axisScaleCached(for: metric)
                var rPath = Path()
                for (i, s) in referenceSamples.enumerated() {
                    let v = value(of: metric, sample: s, baseVol: referenceSamples.first?.volume ?? 0)
                    let pt = CGPoint(x: xOf(s.time), y: valueY(v, axis: ax, top: topPad, ph: ph))
                    if i == 0 { rPath.move(to: pt) } else { rPath.addLine(to: pt) }
                }
                ctx.stroke(rPath, with: .color(Theme.studioMuted(scheme).opacity(0.38)), style: StrokeStyle(lineWidth: 1.2, dash: [2, 3]))
            }
        }

        guard !samples.isEmpty else { return }

        let baseVol = baselineVolume
        // Solid measured lines (actual curves)
        let sampleTimes = samples.map { $0.time }
        for metric in visList {
            let ax = axisScaleCached(for: metric)
            var path = Path()
            let rawVals = samples.map { value(of: metric, sample: $0, baseVol: baseVol) }
            let drawVals: [Double]
            if curveSmoothingEnabled && samples.count >= 4 {
                if metric == .pressure {
                    drawVals = CurveDisplaySmoother.smoothLivePressure(rawVals, timestamps: sampleTimes)
                } else if metric == .flow || metric == .pumpFlow {
                    drawVals = CurveDisplaySmoother.smoothLiveFlow(rawVals, timestamps: sampleTimes)
                } else {
                    drawVals = rawVals
                }
            } else {
                drawVals = rawVals
            }
            for (i, s) in samples.enumerated() {
                let pt = CGPoint(x: xOf(s.time), y: valueY(drawVals[i], axis: ax, top: topPad, ph: ph))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(metric.color(scheme)), style: StrokeStyle(lineWidth: metric == .pressure ? 2.4 : 1.8, lineCap: .round, lineJoin: .round))
        }

        // Endpoint labels with collision avoidance (right of curve end)
        if showEndpointLabels {
            struct EndTag { var y: CGFloat; var text: String; var color: Color }
            var tags: [EndTag] = []
            for metric in visList {
                if let last = samples.last {
                    let ax = axisScaleCached(for: metric)
                    let v = value(of: metric, sample: last, baseVol: baseVol)
                    let y = valueY(v, axis: ax, top: topPad, ph: ph)
                    let txt: String
                    switch metric {
                    case .pressure: txt = String(format: "%.1f bar", v)
                    case .flow: txt = String(format: "%.1f %@", v, flowUnitLabel)
                    case .pumpFlow: txt = String(format: "%.1f mL/s", v)
                    case .temperature: txt = String(format: "%.1f°C", v)
                    case .yield: txt = String(format: "%.1fg", v)
                    case .water: txt = String(format: "%.0f mL", v)
                    }
                    tags.append(EndTag(y: y, text: txt, color: metric.color(scheme)))
                }
            }
            tags.sort { $0.y < $1.y }
            // Push overlapping labels apart (min 19pt gap)
            var adjusted: [CGFloat] = tags.map { min(topPad + ph - 6, max(topPad + 6, $0.y)) }
            for i in 1..<adjusted.count {
                if adjusted[i] - adjusted[i - 1] < 19 {
                    adjusted[i] = adjusted[i - 1] + 19
                }
            }
            if let lastY = adjusted.last, lastY > topPad + ph - 4 {
                let overflow = lastY - (topPad + ph - 4)
                for i in 0..<adjusted.count { adjusted[i] -= overflow }
            }
            for (i, tag) in tags.enumerated() {
                let endX = xOf(samples.last?.time ?? 0)
                let dotRect = CGRect(x: endX - 2.5, y: tag.y - 2.5, width: 5, height: 5)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(tag.color))
                let pillW = max(34, CGFloat(tag.text.count) * 5.1 + 8)
                let pillH: CGFloat = 15
                let pillX = leftPad + pw + 4
                let pillRect = CGRect(x: pillX, y: adjusted[i] - pillH / 2, width: pillW, height: pillH)
                let rr = Path(roundedRect: pillRect, cornerRadius: 4)
                ctx.fill(rr, with: .color(scheme == .dark ? Color(hex: 0x17171B) : Color.white))
                ctx.stroke(rr, with: .color(tag.color.opacity(0.45)), lineWidth: 0.8)
                ctx.draw(ctx.resolve(Text(tag.text).font(.system(size: 8.5, weight: .semibold).monospacedDigit()).foregroundColor(tag.color)),
                         at: CGPoint(x: pillRect.midX, y: pillRect.midY))
            }
        }

        // Inspection crosshair
        if let it = inspectTime {
            // snap to nearest sample
            var snap = samples[0]
            var bestD = abs(snap.time - it)
            for s in samples where abs(s.time - it) < bestD { snap = s; bestD = abs(s.time - it) }
            let cx = xOf(snap.time)
            var vline = Path()
            vline.move(to: CGPoint(x: cx, y: topPad))
            vline.addLine(to: CGPoint(x: cx, y: topPad + ph))
            ctx.stroke(vline, with: .color(Theme.studioInk(scheme).opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for metric in visList {
                let ax = axisScaleCached(for: metric)
                let v = value(of: metric, sample: snap, baseVol: baseVol)
                let vy = valueY(v, axis: ax, top: topPad, ph: ph)
                let r = CGRect(x: cx - 3.5, y: vy - 3.5, width: 7, height: 7)
                ctx.fill(Path(ellipseIn: r), with: .color(metric.color(scheme)))
            }
        }
    }

    private func inspectOverlay(time: Double, visList: [CurveMetric], width w: CGFloat) -> some View {
        // find nearest sample
        var snap = samples[0]
        var bestD = abs(snap.time - time)
        for s in samples where abs(s.time - time) < bestD { snap = s; bestD = abs(s.time - time) }
        let baseVol = baselineVolume

        return HStack(spacing: 10) {
            Text(String(format: "%.1fs", snap.time))
                .font(.caption.bold().monospacedDigit()).foregroundColor(Theme.studioInk(scheme))
            ForEach(visList) { m in
                Text("\(m.title) \(String(format: m == .temperature ? "%.1f" : "%.2f", value(of: m, sample: snap, baseVol: baseVol))) \(unitText(for: m))")
                    .font(.caption2.monospacedDigit()).foregroundColor(m.color(scheme))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.studioCard(scheme).opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme), lineWidth: 1))
        .padding(.top, 22).padding(.leading, 8)
        .allowsHitTesting(false)
    }
}
