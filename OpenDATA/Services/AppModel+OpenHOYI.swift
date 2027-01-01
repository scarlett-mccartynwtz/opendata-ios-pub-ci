// Adapted in part from OpenHOYI PresetSlots.kt, HomeDirectPresetSlots.kt, OpenMcpProposalInbox, GPL-2.0.
import Foundation
import OpenDATACore

extension AppModel {
    // MARK: Event log (for Open MCP list_recent_events)
    func recordEvent(_ kind: String, _ detail: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let line = "\(fmt.string(from: Date())) \(kind) \(detail)"
        eventLog.insert(line, at: 0)
        if eventLog.count > 80 { eventLog = Array(eventLog.prefix(80)) }
        appendStructuredEventFromKind(kind, detail)
    }

    // MARK: A–D preset slots (OpenHOYI PresetSlots.userFacing = 1...4, label 'A'..'D')
    func slotLabel(_ slot: Int) -> String {
        let labels = ["A", "B", "C", "D"]
        guard slot >= 1, slot <= 4 else { return "?" }
        return labels[slot - 1]
    }

    func profileForSlot(_ slot: Int) -> BrewProfile? {
        guard slot >= 1, slot <= 4, settings.presetSlots.count >= slot else { return nil }
        let raw = settings.presetSlots[slot - 1]
        if raw == "empty" || raw.isEmpty { return nil }
        return UUID(uuidString: raw).flatMap { uuid in allProfiles.first(where: { $0.id == uuid }) }
    }

    func bindSlot(_ slot: Int, profile: BrewProfile?) {
        guard slot >= 1, slot <= 4 else { return }
        var slots = settings.presetSlots
        while slots.count < 4 { slots.append("empty") }
        slots[slot - 1] = profile?.id.uuidString ?? "empty"
        settings.presetSlots = slots
        recordEvent("preset.updated", "\(slotLabel(slot)) -> \(profile?.name ?? "空槽")")
    }

    var recentProfiles: [BrewProfile] {
        let resolved = settings.recentProfileIDs.compactMap { s in
            UUID(uuidString: s).flatMap { u in allProfiles.first { $0.id == u } }
        }
        if resolved.isEmpty { return Array(allProfiles.prefix(4)) }
        return resolved
    }

    func touchRecentProfile(_ id: UUID) {
        var list = settings.recentProfileIDs.filter { $0 != id.uuidString }
        list.insert(id.uuidString, at: 0)
        settings.recentProfileIDs = Array(list.prefix(8))
    }

    // MARK: Bean inventory (OpenHOYI bean-core style)
    var preparedBean: BeanBatch? {
        let r = DefaultBeanPolicy.resolve(activeID: settings.activeBeanIDString, defaultID: settings.defaultBeanIDString,
                                          skipDefaultNextShot: settings.skipDefaultBeanNextShot,
                                          validIDs: Set(beanBatches.map { $0.id.uuidString }))
        return UUID(uuidString: r.beanID).flatMap { id in beanBatches.first { $0.id == id } }
    }

    func setDefaultBean(_ b: BeanBatch?) {
        settings.defaultBeanIDString = b?.id.uuidString ?? ""
        recordEvent("bean.default_changed", b?.name ?? "清除默认豆")
        if let b {
            showToast("已将「\(b.name)」设为默认萃取豆")
        } else {
            showToast("已清除默认萃取豆")
        }
    }

    /// 一次性跳过下一杯默认豆；完成一杯有效冲煮后自动恢复默认豆。
    func skipDefaultBeanForNextShot() {
        guard !settings.defaultBeanIDString.isEmpty else { return }
        if settings.activeBeanIDString == settings.defaultBeanIDString { settings.activeBeanIDString = "" }
        settings.skipDefaultBeanNextShot = true
        showToast("下一杯已跳过默认豆，出杯后自动恢复")
    }

    func saveBeanBatch(_ b: BeanBatch) {
        if let idx = beanBatches.firstIndex(where: { $0.id == b.id }) {
            let old = beanBatches[idx]
            beanBatches[idx] = b
            let diff = b.remainingGrams - old.remainingGrams
            if abs(diff) > 0.05 {
                beanLedger.insert(BeanLedgerEntry(batchId: b.id, batchName: b.name, kind: diff >= 0 ? "ADD" : "ADJUST", deltaGrams: diff, note: "库存修正", source: LedgerSource.manualAdjust.rawValue), at: 0)
            }
        } else {
            beanBatches.insert(b, at: 0)
            beanLedger.insert(BeanLedgerEntry(batchId: b.id, batchName: b.name, kind: "ADD", deltaGrams: b.remainingGrams, note: "录入豆仓", source: LedgerSource.manualAdjust.rawValue), at: 0)
        }
        if beanLedger.count > 300 { beanLedger = Array(beanLedger.prefix(300)) }
        LocalStore.save(beanBatches, file: "beans.json")
        LocalStore.save(beanLedger, file: "bean_ledger.json")
        recordEvent("bean.saved", b.name)
        showToast("已保存豆子「\(b.name)」")
    }

    func deleteBeanBatch(id: UUID) {
        guard let removed = beanBatches.first(where: { $0.id == id }) else { return }
        beanBatches.removeAll { $0.id == id }
        if settings.activeBeanIDString == id.uuidString { settings.activeBeanIDString = "" }
        if settings.defaultBeanIDString == id.uuidString { settings.defaultBeanIDString = "" }
        deletedBeanBatches.removeAll { $0.id == id }
        deletedBeanBatches.insert(removed, at: 0)
        if deletedBeanBatches.count > 30 { deletedBeanBatches = Array(deletedBeanBatches.prefix(30)) }
        LocalStore.save(beanBatches, file: "beans.json")
        LocalStore.save(deletedBeanBatches, file: "deleted_beans.json")
        LocalStore.save(beanLedger, file: "bean_ledger.json")
        lastDeletedBeanBatch = removed
        showToast("已删除「\(removed.name)」，可在豆子页顶部撤销")
    }

    /// 撤销上一次删除（软删除恢复，保留原 id 与出入库台账连续性）
    func undoLastDeletedBean() {
        guard let last = lastDeletedBeanBatch else { return }
        restoreDeletedBeanBatch(id: last.id)
    }

    func restoreDeletedBeanBatch(id: UUID) {
        guard let idx = deletedBeanBatches.firstIndex(where: { $0.id == id }) else { return }
        let item = deletedBeanBatches.remove(at: idx)
        if !beanBatches.contains(where: { $0.id == item.id }) {
            beanBatches.insert(item, at: 0)
        }
        if lastDeletedBeanBatch?.id == id { lastDeletedBeanBatch = nil }
        LocalStore.save(beanBatches, file: "beans.json")
        LocalStore.save(deletedBeanBatches, file: "deleted_beans.json")
        showToast("已恢复豆子「\(item.name)」到豆仓")
    }

    func purgeDeletedBeanBatch(id: UUID) {
        deletedBeanBatches.removeAll { $0.id == id }
        if lastDeletedBeanBatch?.id == id { lastDeletedBeanBatch = nil }
        LocalStore.save(deletedBeanBatches, file: "deleted_beans.json")
        showToast("已彻底删除该豆批次")
    }

    func adjustBeanStock(id: UUID, delta: Double, note: String = "手动扣减/补充") {
        guard delta.isFinite, delta != 0, abs(delta) <= 5000 else {
            showToast("库存调整数值无效（须为 ±5000g 内有限数值），已拒绝")
            return
        }
        guard let idx = beanBatches.firstIndex(where: { $0.id == id }) else { return }
        var b = beanBatches[idx]
        b.remainingGrams = min(100000.0, max(0, b.remainingGrams + delta))
        beanBatches[idx] = b
        beanLedger.insert(BeanLedgerEntry(batchId: id, batchName: b.name, kind: delta >= 0 ? "ADD" : "CONSUME", deltaGrams: delta, note: note, source: LedgerSource.manualAdjust.rawValue), at: 0)
        if beanLedger.count > 2000 { beanLedger = Array(beanLedger.prefix(2000)) }
        LocalStore.save(beanBatches, file: "beans.json")
        LocalStore.save(beanLedger, file: "bean_ledger.json")
        showToast("\(b.name) 余量 \(Int(b.remainingGrams))g")
    }

    func prepareBean(_ b: BeanBatch?, doseG: Double? = nil, applyCurveSelection: Bool = true) {
        settings.activeBeanIDString = b?.id.uuidString ?? ""
        if let d = doseG, d >= 3, d <= 60 { settings.preparedDoseG = d }
        else if let b { settings.preparedDoseG = b.doseGrams }
        settings.beanInput.doseG = settings.preparedDoseG
        if let b { settings.beanInput.beanName = b.name }
        recordEvent("bean.prepared", "\(b?.name ?? "清除") · \(settings.preparedDoseG)g")
        if let b, applyCurveSelection { applyBeanSelectionIntelligence(b) }
    }

    /// 从豆仓直接「用它冲」：绑定本杯用豆与设定粉量，智能带出该豆默认曲线或适配烘焙度的意式曲线，进入萃取确认页（不自动开泵）。
    func brewWithBean(_ b: BeanBatch) {
        let usable: (BrewProfile) -> Bool = { p in
            !BrewSafetyPolicy.shouldRouteToPourOverSEQ(p) && self.machine.capabilities.profileBlocker(p) == nil
        }
        var curve: BrewProfile? = nil
        if let cidStr = b.defaultCurveIdString, let cid = UUID(uuidString: cidStr),
           let bound = allProfiles.first(where: { $0.id == cid }), usable(bound) {
            curve = bound
        } else {
            let rl = b.roastLevel
            let kw = rl.contains("深") ? "深" : (rl.contains("浅") ? "浅" : "中")
            curve = allProfiles.first(where: { usable($0) && ($0.roastTag.contains(kw) || $0.name.contains(kw)) })
                ?? allProfiles.first(where: { usable($0) && !rl.isEmpty && $0.roastTag.contains(rl) })
                ?? (usable(selectedProfile) ? selectedProfile : nil)
                ?? allProfiles.first(where: { usable($0) })
        }
        settings.activeBeanIDString = b.id.uuidString
        settings.preparedDoseG = b.doseGrams
        settings.beanInput.doseG = b.doseGrams
        settings.beanInput.beanName = b.name
        if settings.skipDefaultBeanNextShot { settings.skipDefaultBeanNextShot = false }
        openExtraction(profile: curve ?? selectedProfile)
        showToast("用「\(b.name)」冲 · 粉量 \(String(format: "%.1f", b.doseGrams))g，出杯自动扣豆")
    }

    /// 把一条方案曲线保存到曲线库（避免重复 ID 覆盖）并绑定为指定豆子的默认曲线；若豆子尚未入库则先入库。返回保存后的豆子与曲线。
    @discardableResult
    func saveAndBindBeanPlanCurve(draftBean: BeanBatch, curve: BrewProfile) -> (bean: BeanBatch, profile: BrewProfile) {
        var toSave = curve
        if allProfiles.contains(where: { $0.id == toSave.id }) {
            toSave.id = UUID()
        }
        toSave.name = toSave.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(draftBean.name) 意式" : toSave.name
        saveUserProfile(toSave, select: true)
        var bean = draftBean
        bean.name = bean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        bean.doseGrams = min(max(bean.doseGrams, 8), 30)
        bean.defaultCurveIdString = toSave.id.uuidString
        saveBeanBatch(bean)
        return (bean, toSave)
    }

    /// Consume one prepared dose from inventory (called after a brew is logged or explicitly by user).
    func consumePreparedDoseIfNeeded() {
        guard let bean = preparedBean else { return }
        adjustBeanStock(id: bean.id, delta: -settings.preparedDoseG, note: "冲煮出豆")
    }

    // MARK: Proposal inbox (OpenHOYI semantics: confirm opens prefilled native form, NEVER auto-saves)
    func enqueueProposal(_ p: InboxProposal) {
        var copy = p
        if copy.kind == .curve, var prof = copy.profile {
            prof.isAI = true
            copy.profile = prof
        }
        inboxProposals = AuditSafety.boundedProposalInbox(inboxProposals, inserting: copy, key: { "\($0.kind.rawValue)|\($0.title)" }, limit: AuditSafety.proposalInboxLimit)
        LocalStore.save(inboxProposals, file: "inbox_proposals.json")
        recordEvent("proposal.queued", p.title)
    }

    func dismissProposalFromInbox(_ p: InboxProposal) {
        inboxProposals.removeAll { $0.id == p.id }
        LocalStore.save(inboxProposals, file: "inbox_proposals.json")
    }

    func completeProposalSource(_ id: UUID?) {
        guard let id else { return }
        inboxProposals.removeAll { $0.id == id }
        LocalStore.save(inboxProposals, file: "inbox_proposals.json")
    }

    /// Opens the corresponding native prefilled editor/form. Does NOT save anything by itself.
    func openProposalInNativeEditor(_ p: InboxProposal) {
        switch p.kind {
        case .curve:
            if let prof = p.profile { editorLaunch = EditorLaunch(profile: prof, sourceProposalID: p.id) }
        case .beanEntry:
            if let b = p.bean { beanFormDraft = b }
        case .brewReview:
            if let sid = p.shotID, shots.contains(where: { $0.id == sid }) {
                reviewDraftLaunch = ReviewDraftLaunch(shotID: sid, initialText: p.reviewText, initialRating: p.reviewRating, initialTags: p.reviewTags, sourceProposalID: p.id)
            } else {
                showToast("对应的历史萃取记录已不存在")
            }
        }
    }

    func presentAIChat(prompt: String? = nil, shotID: UUID? = nil) {
        ai.queuedPrompt = prompt
        ai.queuedCompletionShotID = shotID
        isAIChatPresented = true
    }

    func profileUsageCount(_ id: UUID) -> Int {
        let count = shots.filter { $0.profileId == id }.count
        return count
    }

    /// 单次遍历历史记录生成使用次数表，避免列表渲染与排序时对每个曲线重复全扫 shots
    func profileUsageCountMap() -> [UUID: Int] {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(64)
        for s in shots {
            map[s.profileId, default: 0] += 1
        }
        return map
    }

    /// Parses an AI/MCP curve JSON dictionary into a validated BrewProfile, preserving unchanged fields if replacing.
    func parseCurveDictionary(_ dict: [String: Any]) throws -> BrewProfile {
        let root: [String: Any]
        if let nested = dict["curve"] as? [String: Any] { root = nested }
        else if let nested = dict["profile"] as? [String: Any] { root = nested }
        else { root = dict }

        guard let name = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw ModbusProtocolError.invalidArgument("缺少曲线名称 name")
        }
        let roastTag = (root["roastTag"] as? String) ?? (root["tag"] as? String) ?? "AI 定制"
        let brewTempC = InputSafety.safeInt(from: (root["temperatureC"] as? NSNumber) ?? (root["brewTempC"] as? NSNumber), default: (root["brewTempC"] as? Int) ?? 92, min: 75, max: 105)
        let finishKind: FinishKind
        if let fk = root["finishKind"] as? String {
            finishKind = (fk == "volume" || fk.lowercased().contains("ml")) ? .volume : .weight
        } else {
            finishKind = .weight
        }
        let finishValue: Double
        if let fv = (root["finishValue"] as? NSNumber)?.doubleValue, fv.isFinite { finishValue = fv }
        else if let fv = (root["targetYieldG"] as? NSNumber)?.doubleValue { finishValue = fv }
        else { finishValue = finishKind == .weight ? 36 : 90 }

        guard let stagesRaw = root["stages"] as? [[String: Any]], !stagesRaw.isEmpty else {
            throw ModbusProtocolError.invalidArgument("stages 必须为非空数组（1–12 段）")
        }
        var stages: [BrewStage] = []
        for (idx, s) in stagesRaw.enumerated() {
            let label = (s["label"] as? String) ?? (s["name"] as? String) ?? "阶段 \(idx + 1)"
            let priRaw = ((s["priority"] as? String) ?? (s["controlMode"] as? String) ?? "pressure").lowercased()
            let priority: StagePriority = priRaw.contains("flow") ? .flow : .pressure
            let pressure = InputSafety.finiteDouble((s["pressure"] as? NSNumber)?.doubleValue ?? (s["pressureBar"] as? NSNumber)?.doubleValue, default: 0)
            let flow = InputSafety.finiteDouble((s["flow"] as? NSNumber)?.doubleValue ?? (s["flowMlS"] as? NSNumber)?.doubleValue, default: 0)
            let wait = InputSafety.safeInt((s["waitAfter"] as? NSNumber)?.doubleValue ?? (s["waitS"] as? NSNumber)?.doubleValue, default: 0, min: 0, max: 60)
            let durSafe = InputSafety.safeInt((s["duration"] as? NSNumber)?.doubleValue ?? (s["durationS"] as? NSNumber)?.doubleValue, default: 10, min: 1, max: 120)
            let swRaw = (s["stageWeightG"] as? NSNumber)?.doubleValue
            let stageWeight: Double? = (swRaw != nil && swRaw!.isFinite && swRaw! > 0) ? min(swRaw!, 200) : nil
            stages.append(BrewStage(label: String(label.prefix(20)), duration: durSafe, priority: priority,
                                    pressure: min(max(pressure, 0), 12), flow: min(max(flow, 0), 10),
                                    waitAfter: idx == stagesRaw.count - 1 ? 0 : min(wait, 60),
                                    stageWeightG: stageWeight))
        }
        var p = BrewProfile(name: String(name.prefix(40)), notes: (root["notes"] as? String) ?? "", roastTag: roastTag,
                            brewTempC: min(max(brewTempC, 85), 100), finishKind: finishKind, finishValue: finishValue,
                            autoLink: (root["autoLink"] as? Bool) ?? false, stages: stages, isAI: true)
        if let idStr = root["id"] as? String, let uuid = UUID(uuidString: idStr), userProfiles.contains(where: { $0.id == uuid }) {
            p.id = uuid
        }
        p = ProfileSanitizer.sanitize(p, maxPressure: settings.maxAutoPressure, maxFlow: ProfileCompiler.defaultMaxFlowMlS).profile
        let issues = ProfileCompiler.validationErrors(p, maxPressure: settings.maxAutoPressure, maxFlow: ProfileCompiler.defaultMaxFlowMlS)
        guard issues.isEmpty else {
            throw ModbusProtocolError.invalidArgument("曲线安全校验未通过：" + issues.joined(separator: "；"))
        }
        return p
    }
}


@MainActor
extension AppModel {
    func clearLivePreviewSamples() {
        liveCurveSamples = []
    }
}
