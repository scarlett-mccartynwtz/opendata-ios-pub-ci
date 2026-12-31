import Foundation
import SwiftUI
import OpenDATACore

/// 手冲 SEQ 执行器：支持「机器变流自动手冲」与「手动壶冲 App 引导」两种模式。
/// 安全红线：用户停止或机身停泵后绝不自动重新开泵；流量计长时间无响应自动停泵熔断。
@MainActor
final class PourOverSEQRunner: ObservableObject {
    /// 停泵连续未确认时的外部升级回调（由 AppModel 注入提示与全局兜底停泵）。
    var onStopFailure: ((String) -> Void)? = nil
    @Published private(set) var isRunning = false
    @Published private(set) var isResting = false
    @Published private(set) var isCompleted = false
    @Published private(set) var currentStepIndex = 0
    @Published private(set) var remainingRestSeconds = 0
    @Published private(set) var deliveredInStepMl: Double = 0
    @Published private(set) var totalDeliveredMl: Double = 0
    @Published private(set) var currentTempC: Int = 93
    @Published private(set) var statusText = ""
    @Published var errorText: String? = nil

    private(set) var profile: BrewProfile?
    private(set) var steps: [PourOverStepSpec] = []
    private(set) var doseG: Double = 15
    private(set) var mode: String = "machine"

    private weak var machine: MachineManager?
    private var weightProvider: (() -> (hasFresh: Bool, weight: Double))?
    private var runTask: Task<Void, Never>?
    private var userRequestedStop = false
    private var skipFlag = false
    private var volumeOffsetMl: Double = 0
    private var lastRawVolumeMl: Double = 0

    var currentStep: PourOverStepSpec? {
        guard steps.indices.contains(currentStepIndex) else { return nil }
        return steps[currentStepIndex]
    }

    /// 当前正在运行 SEQ 的 BrewProfile（供 AppModel 追踪器归档时使用配方名与粉量，而非「自由手滑变流」）。
    var activeProfileForTracking: BrewProfile? {
        isRunning ? profile : nil
    }

    func start(profile: BrewProfile, doseG: Double, mode: String,
               machine: MachineManager,
               weightProvider: @escaping () -> (hasFresh: Bool, weight: Double)) {
        stop(cancelOnly: true)
        self.profile = profile
        self.mode = mode
        self.doseG = max(3, doseG)
        self.steps = PourOverSEQLogic.steps(from: profile)
        self.machine = machine
        self.weightProvider = weightProvider
        self.userRequestedStop = false
        self.skipFlag = false
        self.isCompleted = false
        self.isResting = false
        self.errorText = nil
        self.currentStepIndex = 0
        self.totalDeliveredMl = 0
        self.deliveredInStepMl = 0

        guard !self.steps.isEmpty else {
            self.errorText = "没有可执行的手冲段"
            return
        }
        if mode == "machine" && !machine.isConnected && !machine.isMockMode {
            self.errorText = "机器自动手冲需要先连接咖啡机（也可切换到「手动壶冲引导」使用）"
            return
        }
        if mode == "machine" && !machine.supportsLiveFreeSession {
            self.errorText = LITAControlPolicy.seqAutoUnsupportedMessage
            return
        }
        if mode == "machine" && !machine.capabilities.supportsFlowControl {
            self.errorText = "\(machine.machineModel.displayName) 为单泵机型，不支持机器变流自动手冲，请切换到「手动壶冲引导」"
            return
        }
        if mode == "machine" && !machine.isMockMode && !machine.config.brewBoilerEnabled {
            self.errorText = "冲泡锅炉未开启：机器自动手冲需先开启冲泡锅炉并预热（不会开泵冷萃）"
            return
        }

        isRunning = true
        runTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if mode == "machine" {
                await self.runMachineSequence()
            } else {
                await self.runGuideSequence()
            }
        }
    }

    func stop(cancelOnly: Bool = false) {
        userRequestedStop = true
        runTask?.cancel()
        runTask = nil
        let wasActive = isRunning
        isRunning = false
        isResting = false
        if wasActive && !cancelOnly {
            if mode == "machine", let m = machine {
                statusText = "正在确认停泵…"
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.stopMachinePumpConfirmed(m, context: "手动停止 SEQ")
                    if !self.isRunning && self.errorText == nil {
                        self.statusText = "已手动停止手冲 SEQ"
                    }
                }
            } else {
                statusText = "已手动停止手冲 SEQ"
            }
        }
    }

    /// 带 3 次确认重试的停泵；全部失败时给出显著错误提示并触发 onStopFailure 全局兜底，绝不静默吞错。
    @discardableResult
    private func stopMachinePumpConfirmed(_ m: MachineManager, context: String) async -> Bool {
        m.setFreeTargetLive(mode: .flow, target: 0, immediate: true)
        var lastErr: String = ""
        for _ in 0..<3 {
            do {
                try await m.stopBrewing()
                return true
            } catch {
                lastErr = error.localizedDescription
            }
        }
        let msg = "\(context)：停泵指令 3 次未确认（\(lastErr)）！请立即按咖啡机机身停止键或首页红色停止按钮！"
        errorText = msg
        statusText = msg
        onStopFailure?(msg)
        return false
    }

    /// 手动推进：注水阶段提前结束本段进水，浸泡阶段立即结束浸泡进入下一段。
    func advanceManually() {
        skipFlag = true
    }

    private func compensatedMachineVolume() -> Double {
        guard let m = machine else { return 0 }
        let raw = m.telemetry.volumeMl
        let vc = FreehandLiveLogic.volumeCompensation(rawVolume: raw, previousRawVolume: lastRawVolumeMl, currentOffset: volumeOffsetMl)
        volumeOffsetMl = vc.offset
        lastRawVolumeMl = raw
        return vc.compensated
    }

    private func runMachineSequence() async {
        guard let machine else { return }
        lastRawVolumeMl = machine.telemetry.volumeMl
        volumeOffsetMl = 0
        var completedWaterBeforeStep = 0.0

        for idx in steps.indices {
            if Task.isCancelled || userRequestedStop { return }
            currentStepIndex = idx
            isResting = false
            skipFlag = false
            deliveredInStepMl = 0
            let step = steps[idx]
            currentTempC = step.temperatureC
            let targetMl = Double(step.volumeMl)
            let flow = min(10.0, max(1.0, step.flowMlS))

            // 设水温并做安全确认：首段必须等锅炉实测水温达标才开泵；后续段写温失败立即安全停泵，绝不吞错继续冲煮。
            if idx == 0 {
                do {
                    try await machine.ensureBrewTemperatureReady(targetC: currentTempC, toleranceC: 2.5, allowSetTarget: true, timeoutSec: 120) { [weak self] cur in
                        self?.statusText = String(format: "调温锅炉至 %d°C（当前 %.1f°C）…", self?.currentTempC ?? Int(cur.rounded()), cur)
                    }
                } catch {
                    isRunning = false
                    isResting = false
                    if Task.isCancelled || userRequestedStop { return }
                    errorText = "预热未达标，已取消开泵：\(error.localizedDescription)"
                    return
                }
            } else {
                do {
                    try await machine.setBrewTemperature(currentTempC)
                } catch {
                    let ctx = "第 \(idx + 1) 段水温设定失败停泵"
                    errorText = "设定第 \(idx + 1) 段水温失败：\(error.localizedDescription)"
                    await stopMachinePumpConfirmed(machine, context: ctx)
                    isRunning = false
                    isResting = false
                    return
                }
                if !Task.isCancelled && !userRequestedStop, abs(machine.telemetry.brewTempC - Double(currentTempC)) > 3.0 {
                    let settleDeadline = Date().addingTimeInterval(15)
                    while !Task.isCancelled && !userRequestedStop, Date() < settleDeadline {
                        if BrewSafetyPolicy.heatReady(telemetryTempC: machine.telemetry.brewTempC, targetTempC: Double(currentTempC), toleranceC: 2.5) { break }
                        statusText = String(format: "等待水温接近 %d°C（当前 %.1f°C）…", currentTempC, machine.telemetry.brewTempC)
                        try? await Task.sleep(nanoseconds: 400_000_000)
                    }
                }
            }
            if Task.isCancelled || userRequestedStop { return }

            // 进入/保持在自由变流模式（绝不在用户已停止的情况下重启泵）
            if machine.runStatus != .freeVariable {
                guard machine.isFreeModeTransitioning || machine.runStatus == .idle else {
                    finishStoppedSafely(message: "机器当前不在可注水状态，手冲 SEQ 已安全结束")
                    return
                }
                if machine.runStatus == .idle {
                    do {
                        try await machine.switchOrTakeOverToFreeSession(mode: .flow, target: flow)
                    } catch {
                        errorText = "启动第 \(idx + 1) 段失败：\(error.localizedDescription)"
                        isRunning = false
                        return
                    }
                }
            } else {
                machine.setFreeTargetLive(mode: .flow, target: flow, immediate: true)
            }

            let startWater = compensatedMachineVolume()
            let stageStart = Date()
            let maxStageSeconds = max(45.0, Double(step.volumeMl) / max(0.8, flow) * 3.0 + 20.0)
            statusText = "第 \(idx + 1)/\(steps.count) 段 · 目标 \(step.volumeMl)ml · \(currentTempC)°C"

            // 段内注水循环
            var nonFreeTicks = 0
            var reachedTarget = false
            while !Task.isCancelled && !userRequestedStop {
                if skipFlag { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
                if machine.runStatus != .freeVariable && !machine.isFreeModeTransitioning {
                    nonFreeTicks += 1
                    if nonFreeTicks >= 8 {
                        finishStoppedSafely(message: "机器端已停止出水（第 \(idx + 1) 段后结束，不自动重启泵）")
                        return
                    }
                    continue
                }
                nonFreeTicks = 0
                let curWater = compensatedMachineVolume()
                let delivered = max(0.0, curWater - startWater)
                deliveredInStepMl = delivered
                totalDeliveredMl = completedWaterBeforeStep + delivered
                let elapsed = Date().timeIntervalSince(stageStart)
                // 超时熔断：流量计故障或水路堵塞导致迟迟不达目标水量，立即停泵防超萃/溢出
                if elapsed > maxStageSeconds && delivered < targetMl * 0.85 {
                    let fuseMsg = "第 \(idx + 1) 段超过安全时限仍未达到目标水量（可能流量计异常或水箱缺水），已触发自动停泵保护！"
                    errorText = fuseMsg
                    _ = await stopMachinePumpConfirmed(machine, context: "超时熔断停泵")
                    isRunning = false
                    isResting = false
                    return
                }
                if delivered >= targetMl - 0.5 {
                    reachedTarget = true
                    break
                }
            }
            if Task.isCancelled || userRequestedStop { return }

            // 记录本段水量
            completedWaterBeforeStep += min(targetMl, max(0, deliveredInStepMl))
            totalDeliveredMl = completedWaterBeforeStep

            // 浸泡（非末段且有 rest）
            let rest = idx < steps.count - 1 ? max(0, step.restAfterSeconds) : 0
            if rest >= 1 {
                isResting = true
                skipFlag = false
                machine.setFreeTargetLive(mode: .flow, target: 0.0, immediate: true)
                // HOYI 式主动超前升温在 DATA-S 上的正确实现：利用浸泡窗口提前写入下一目标水温 reg 9，让机身自身 PID 在浸泡期升温；
                // 下一循环段首仍有严格 setBrewTemperature do/catch 与温度逼近检查，写温失败绝不开泵。
                let nextTempForPreheat = steps[idx + 1].temperatureC
                if abs(machine.config.brewTempTarget - nextTempForPreheat) >= 1 {
                    try? await machine.setBrewTemperature(nextTempForPreheat)
                }
                let restEnd = Date().addingTimeInterval(Double(rest))
                remainingRestSeconds = rest
                statusText = "浸泡中 · 第 \(idx + 1) 段后休息 \(rest)s（下一段 \(steps[idx + 1].temperatureC)°C）"
                while !Task.isCancelled && !userRequestedStop {
                    if skipFlag { break }
                    let left = Int(ceil(restEnd.timeIntervalSince(Date())))
                    remainingRestSeconds = max(0, left)
                    if left <= 0 { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                isResting = false
                if Task.isCancelled || userRequestedStop { return }
            }
            _ = reachedTarget
        }

        guard !Task.isCancelled else { return }
        let ok = await stopMachinePumpConfirmed(machine, context: "手冲 SEQ 结束停泵")
        isRunning = false
        isResting = false
        if ok {
            isCompleted = true
            statusText = "手冲 SEQ 已完成 ✓ 共注水约 \(Int(totalDeliveredMl.rounded())) ml"
        }
    }

    private func runGuideSequence() async {
        var completedWaterBeforeStep = 0.0
        for idx in steps.indices {
            if Task.isCancelled || userRequestedStop { return }
            currentStepIndex = idx
            isResting = false
            skipFlag = false
            deliveredInStepMl = 0
            let step = steps[idx]
            currentTempC = step.temperatureC
            let targetMl = Double(step.volumeMl)
            let startWeight = currentScaleWeightSafe()
            statusText = "请注水到 \(step.volumeMl)ml · 建议水温 \(currentTempC)°C"

            let pourDeadline = Date().addingTimeInterval(Double(PourOverSEQLogic.estimatedPourSeconds(volumeMl: step.volumeMl, flowMlS: step.flowMlS)) + 20)
            while !Task.isCancelled && !userRequestedStop {
                if skipFlag { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
                let w = currentScaleWeightSafe()
                let added = w >= 0 ? max(0.0, w - startWeight) : 0
                deliveredInStepMl = added
                totalDeliveredMl = completedWaterBeforeStep + added
                if added >= targetMl - 0.8 {
                    break
                }
                if w < 0 && Date() > pourDeadline {
                    break
                }
            }
            if Task.isCancelled || userRequestedStop { return }
            completedWaterBeforeStep += targetMl
            totalDeliveredMl = completedWaterBeforeStep
            skipFlag = false

            let rest = idx < steps.count - 1 ? max(0, step.restAfterSeconds) : 0
            if rest >= 1 {
                isResting = true
                let restEnd = Date().addingTimeInterval(Double(rest))
                statusText = "滴滤浸泡 \(rest)s · 下一段 \(steps[idx + 1].volumeMl)ml / \(steps[idx + 1].temperatureC)°C"
                while !Task.isCancelled && !userRequestedStop {
                    if skipFlag { break }
                    let left = Int(ceil(restEnd.timeIntervalSince(Date())))
                    remainingRestSeconds = max(0, left)
                    if left <= 0 { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                isResting = false
                skipFlag = false
            }
        }
        guard !Task.isCancelled else { return }
        isRunning = false
        isResting = false
        isCompleted = true
        statusText = "手冲完成 ✓ 请移杯享用"
    }

    private func currentScaleWeightSafe() -> Double {
        if let wp = weightProvider {
            let r = wp()
            return r.hasFresh ? r.weight : -1
        }
        return -1
    }

    private func finishStoppedSafely(message: String) {
        isRunning = false
        isResting = false
        statusText = message
    }
}
