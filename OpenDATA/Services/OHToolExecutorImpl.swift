import Foundation
import OpenDATACore

extension AppModel {
    // MARK: - Shared helpers
    private func ohEncode(_ value: Any) -> String {
        let clean = ohCleanJSON(value)
        guard JSONSerialization.isValidJSONObject(clean),
              let d = try? JSONSerialization.data(withJSONObject: clean) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    private func ohCleanJSON(_ v: Any) -> Any {
        let m = Mirror(reflecting: v)
        if m.displayStyle == .optional {
            guard let child = m.children.first else { return NSNull() }
            return ohCleanJSON(child.value)
        }
        if v is NSNull { return NSNull() }
        if let d = v as? [String: Any] { return d.mapValues { ohCleanJSON($0) } }
        if let a = v as? [Any] { return a.map { ohCleanJSON($0) } }
        return v
    }

    private func ohR1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private func ohR2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private func ohArgInt(_ args: [String: Any], _ key: String, _ def: Int) -> Int {
        (args[key] as? Int) ?? (args[key] as? NSNumber)?.intValue ?? def
    }
    private func ohArgDouble(_ args: [String: Any], _ key: String, _ def: Double) -> Double {
        (args[key] as? Double) ?? (args[key] as? NSNumber)?.doubleValue ?? def
    }

    private func curveBrief(_ p: BrewProfile) -> [String: Any] {
        [
            "id": p.id.uuidString, "name": p.name, "roastTag": p.roastTag, "brewTempC": p.brewTempC,
            "finishKind": p.finishKind.rawValue, "finishValue": p.finishValue, "stageCount": p.stages.count,
            "totalDurationS": ohR1(p.totalDuration), "isAI": p.isAI, "notes": p.notes
        ]
    }

    private func profileFullDict(_ p: BrewProfile) -> [String: Any] {
        let stages: [[String: Any]] = p.stages.map { s in
            ["label": s.label, "duration": s.duration, "priority": s.priority.rawValue, "pressure": s.pressure, "flow": s.flow, "waitAfter": s.waitAfter]
        }
        return [
            "id": p.id.uuidString, "name": p.name, "roastTag": p.roastTag, "brewTempC": p.brewTempC,
            "finishKind": p.finishKind.rawValue, "finishValue": p.finishValue, "autoLink": p.autoLink,
            "notes": p.notes, "stages": stages
        ]
    }

    private func shotBrief(_ s: ShotRecord) -> [String: Any] {
        let fmt = ISO8601DateFormatter()
        return [
            "shotId": s.id.uuidString, "time": fmt.string(from: s.startedAt), "profile": s.profileName,
            "bean": s.beanName, "doseG": ohR1(s.doseG), "targetYieldG": ohR1(s.targetYieldG),
            "measuredYieldG": ohR1(s.measuredYieldG), "durationS": ohR1(s.durationS),
            "peakPressureBar": ohR1(s.peakPressure), "avgPressureBar": ohR1(s.avgPressure),
            "tasteTags": s.tasteTags, "rating": s.rating, "mock": s.isMock
        ]
    }

    private func samplesPayload(for shot: ShotRecord, maxPoints: Int) -> [String: Any] {
        let samples = shot.samples
        let cap = min(max(maxPoints, 10), 160)
        let step = max(1, samples.count / cap)
        let picked = Array(stride(from: 0, to: samples.count, by: step).map { samples[$0] }.prefix(cap))
        let arr: [[String: Any]] = picked.map { p in
            ["elapsedMs": Int((p.time * 1000).rounded()), "pressureBar": ohR1(p.pressure), "pumpFlowMlS": ohR2(p.flow),
             "scaleWeightG": ohR1(p.weight), "pumpVolumeMl": ohR1(p.volume), "brewTempC": ohR1(p.temp)]
        }
        return [
            "shotId": shot.id.uuidString, "profile": shot.profileName, "count": arr.count,
            "totalSamples": samples.count, "thinned": arr.count < samples.count,
            "note": "pumpFlowMlS 是机器泵流量 mL/s，scaleWeightG 可能为机身/直连秤读数，秤未连接或预浸浸泡时读数含义见原记录；elapsedMs 是采样偏移而非机器计时。",
            "samples": arr
        ]
    }

    private func beanBrief(_ b: BeanBatch) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        return [
            "batchId": b.id.uuidString, "name": b.name, "roaster": b.roaster, "origin": b.origin,
            "process": b.process, "variety": b.variety, "roastLevel": b.roastLevel,
            "roastDate": b.roastDate.map { iso.string(from: $0) } as Any, "restDays": b.restDays() as Any,
            "restStatus": b.restStatusText(), "remainingGrams": ohR1(b.remainingGrams), "doseGrams": b.doseGrams,
            "flavorNotes": b.flavorNotes, "grindNote": b.grindNote, "isPinned": b.isPinned
        ]
    }

    private func machineSnapshotDict() -> [String: Any] {
        let m = machine, t = m.telemetry, c = m.config
        var presets: [String: Any] = [:]
        for slot in 1...4 {
            if let p = profileForSlot(slot) { presets[slotLabel(slot)] = curveBrief(p) }
            else { presets[slotLabel(slot)] = NSNull() }
        }
        return [
            "connected": m.isConnected, "ready": m.isReady, "mockMode": m.isMockMode,
            "sleepState": m.isConnected ? (m.isBrewingLikeState ? "active" : "awake") : "unknown",
            "deviceName": m.connectedDeviceName, "firmware": m.firmwareVersion as Any,
            "profileFormat": m.effectiveFormat.label, "runStatus": m.runStatus.rawValue, "runStatusLabel": m.runStatus.label,
            "brewTempC": ohR1(t.brewTempC), "brewTempTargetC": c.brewTempTarget, "brewHeatingEnabled": c.brewBoilerEnabled,
            "steamTempC": ohR1(t.steamTempC), "steamTempTargetC": c.steamTempTarget, "steamHeatingEnabled": c.steamBoilerEnabled,
            "pressureBar": ohR1(t.pressureBar), "pumpFlowMlS": ohR2(t.flowMlS), "scaleWeightG": ohR1(t.weightG),
            "alarmCode": t.errorCode, "alarmText": t.errorText as Any,
            "directScale": ["connected": scale.isConnected, "name": scale.connectedName, "weightG": ohR1(scale.weightG), "flowG": ohR2(scale.flowMlS), "batteryPercent": scale.batteryPercent as Any],
            "machineScaleName": m.connectedScaleName as Any, "presetsAD": presets,
            "preparedBean": preparedBean.map { beanBrief($0) } as Any, "preparedDoseG": settings.preparedDoseG,
            "connectionState": m.linkRecoveryStage > 0 ? "recovering" : (m.isConnected ? "connected" : "disconnected"),
            "linkRecoveryStage": m.linkRecoveryStage,
            "lifecycle": m.isBrewingLikeState ? "brewing" : "standby",
            "alarms": t.errorCode != 0 ? [t.errorText] : [String](),
            "latestCompletedShotId": lastCompletedUnratedShotID?.uuidString as Any
        ]
    }

    private func buildBeanFromArgs(_ args: [String: Any]) -> BeanBatch? {
        guard let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        var roastDate: Date? = nil
        if let isoStr = args["roastDateISO"] as? String { roastDate = ISO8601DateFormatter().date(from: isoStr) }
        return BeanBatch(
            name: String(name.prefix(40)),
            roaster: (args["roaster"] as? String) ?? "",
            origin: (args["origin"] as? String) ?? "",
            process: (args["process"] as? String) ?? "",
            variety: (args["variety"] as? String) ?? "",
            roastLevel: (args["roastLevel"] as? String) ?? "浅烘",
            brewStyle: (args["brewStyle"] as? String) ?? "意式",
            roastDate: roastDate,
            restTargetDays: min(max(ohArgInt(args, "restTargetDays", 7), 0), 90),
            remainingGrams: min(max(ohArgDouble(args, "remainingGrams", 200), 0), 10000),
            doseGrams: min(max(ohArgDouble(args, "doseGrams", 18), 3), 60),
            flavorNotes: (args["flavorNotes"] as? String) ?? "",
            grindNote: (args["grindNote"] as? String) ?? ""
        )
    }

    /// M31：只把 args 中显式出现且有效的键合入既有豆批次，其余字段原样保留。
    private func mergeBeanFields(_ base: BeanBatch, args: [String: Any]) -> BeanBatch {
        var out = base
        if let v = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { out.name = String(v.prefix(40)) }
        if let v = args["roaster"] as? String { out.roaster = v }
        if let v = args["origin"] as? String { out.origin = v }
        if let v = args["process"] as? String { out.process = v }
        if let v = args["variety"] as? String { out.variety = v }
        if let v = args["roastLevel"] as? String { out.roastLevel = v }
        if let v = args["brewStyle"] as? String { out.brewStyle = v }
        if let v = args["roastDateISO"] as? String, let d = ISO8601DateFormatter().date(from: v) { out.roastDate = d }
        if let n = args["restTargetDays"] as? NSNumber { out.restTargetDays = InputSafety.safeInt(n.doubleValue, default: base.restTargetDays, min: 0, max: 90) }
        if let n = args["remainingGrams"] as? NSNumber {
            let g = InputSafety.finiteDouble(n.doubleValue, default: base.remainingGrams)
            out.remainingGrams = min(max(g, 0), 10000)
        }
        if let n = args["doseGrams"] as? NSNumber {
            let g = InputSafety.finiteDouble(n.doubleValue, default: base.doseGrams)
            out.doseGrams = min(max(g, 3), 60)
        }
        if let v = args["flavorNotes"] as? String { out.flavorNotes = v }
        if let v = args["grindNote"] as? String { out.grindNote = v }
        return out
    }

    // MARK: - HOYI.AI tool dispatcher
    func executeAITool(name: String, args: [String: Any], box: OHTurnBox) async -> OHToolOutcome {
        switch name {
        case "machine_context":
            return OHToolOutcome(text: ohEncode(machineSnapshotDict()))

        case "list_curves":
            let offset = min(max(ohArgInt(args, "offset", 0), 0), 500)
            let limit = min(max(ohArgInt(args, "limit", 10), 1), 10)
            let all = allProfiles
            let slice = offset < all.count ? Array(all[offset..<min(offset + limit, all.count)]) : []
            slice.forEach { box.readCurveIDs.insert($0.id.uuidString) }
            return OHToolOutcome(text: ohEncode(["total": all.count, "offset": offset, "count": slice.count, "curves": slice.map { curveBrief($0) }]))

        case "custom_curve_document":
            guard let idStr = args["id"] as? String, let uuid = UUID(uuidString: idStr),
                  let p = allProfiles.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "curve_not_found", "message": "未找到该 id 的曲线，请先用 list_curves 读取真实 id，不要猜测 UUID。"]))
            }
            box.readCurveIDs.insert(p.id.uuidString)
            return OHToolOutcome(text: ohEncode(profileFullDict(p)))

        case "extraction_history":
            let offset = min(max(ohArgInt(args, "offset", 0), 0), 500)
            let limit = min(max(ohArgInt(args, "limit", 10), 1), 10)
            let beanFilter = (args["beanName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let filtered = beanFilter.isEmpty ? shots : shots.filter { $0.beanName.localizedCaseInsensitiveContains(beanFilter) }
            let slice = offset < filtered.count ? Array(filtered[offset..<min(offset + limit, filtered.count)]) : []
            return OHToolOutcome(text: ohEncode(["total": filtered.count, "offset": offset, "count": slice.count, "history": slice.map { shotBrief($0) }]))

        case "extraction_samples":
            guard let sid = args["shotId"] as? String, let uuid = UUID(uuidString: sid),
                  let shot = shots.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "shot_not_found", "message": "未找到对应 shotId 的萃取记录；请改用其他证据或告知用户记录不存在，切勿使用其他杯替代。"]))
            }
            return OHToolOutcome(text: ohEncode(samplesPayload(for: shot, maxPoints: ohArgInt(args, "maxPoints", 60))))

        case "bean_inventory":
            let sorted = beanBatches.sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.createdAt > b.createdAt }
            return OHToolOutcome(text: ohEncode(["count": sorted.count, "beans": sorted.prefix(30).map { beanBrief($0) }]))

        case "bean_detail":
            guard let idStr = args["batchId"] as? String, let uuid = UUID(uuidString: idStr),
                  let b = beanBatches.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "bean_not_found"]))
            }
            return OHToolOutcome(text: ohEncode(beanBrief(b)))

        case "present_curve_cards":
            let ids = (args["ids"] as? [String]) ?? []
            guard !ids.isEmpty else {
                return OHToolOutcome(text: ohEncode(["ok": false, "error": "ids 不能为空；默认只选最匹配的 1 条曲线"]))
            }
            let bad = ids.filter { !box.readCurveIDs.contains($0) }
            if !bad.isEmpty {
                return OHToolOutcome(text: ohEncode(["ok": false, "error": "以下曲线 ID 本轮尚未通过 list_curves / custom_curve_document 读取，请先读取再展示卡片", "invalidIds": bad]))
            }
            let resolved = ids.compactMap { sid in UUID(uuidString: sid).flatMap { u in allProfiles.first { $0.id == u } } }
            return OHToolOutcome(text: ohEncode(["ok": true, "cardCount": resolved.count, "note": "曲线卡仅用于展示与进入原生编辑器，不代表已保存、已下发或已启动萃取。"]),
                                 curveCards: resolved)

        case "propose_custom_curve":
            do {
                let p = try parseCurveDictionary(args)
                let reason = (args["reason"] as? String) ?? p.notes
                let prop = InboxProposal(kind: .curve, title: "曲线提案：\(p.name)",
                                         summary: "\(p.brewTempC)°C · 目标 \(Int(p.finishValue))\(p.finishKind == .weight ? "g" : "mL") · \(p.stages.count) 阶段" + (reason.isEmpty ? "" : " · " + String(reason.prefix(40))),
                                         source: "DATA.AI", profile: p)
                enqueueProposal(prop)
                return OHToolOutcome(text: ohEncode([
                    "status": "awaiting_editor", "saved": false, "proposalId": prop.id.uuidString, "draftName": p.name,
                    "message": "提案已生成并进入待确认区。只有用户在原生编辑器中点「保存到曲线库」才算保存；未经用户操作不会写入机器。请用简短文字说明曲线思路并提示点击卡片上的「在编辑器中确认保存」。"
                ]), curveProposal: prop)
            } catch {
                return OHToolOutcome(text: ohEncode(["status": "rejected_validation", "error": error.localizedDescription, "hint": "请修正压力/流量/时长/段数约束后重新生成，不要原样重发。"]))
            }

        case "propose_bean_entry":
            guard let bean = buildBeanFromArgs(args) else {
                return OHToolOutcome(text: ohEncode(["error": "缺少豆子名称 name"]))
            }
            let prop = InboxProposal(kind: .beanEntry, title: "豆子入库草稿：\(bean.name)",
                                     summary: "\(bean.roastLevel) · \(bean.process.isEmpty ? "处理法未填" : bean.process) · \(Int(bean.remainingGrams))g",
                                     source: "DATA.AI", bean: bean)
            enqueueProposal(prop)
            return OHToolOutcome(text: ohEncode(["status": "awaiting_form", "saved": false, "proposalId": prop.id.uuidString,
                                                "message": "入库草稿已生成，需用户点开草稿表单并确认保存后才写入豆仓。"]), beanProposal: prop)

        case "propose_brew_review":
            guard let sid = args["shotId"] as? String, let uuid = UUID(uuidString: sid),
                  let shot = shots.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "shot_not_found：请先用 extraction_history 读取真实 shotId"]))
            }
            let review = (args["reviewText"] as? String) ?? ""
            let rating = min(max(ohArgInt(args, "rating", 0), 0), 5)
            let tags = (args["tasteTags"] as? [String]) ?? []
            let prop = InboxProposal(kind: .brewReview, title: "复盘笔记草稿：\(shot.profileName)",
                                     summary: String(review.prefix(60)), source: "DATA.AI", shotID: uuid,
                                     reviewText: review, reviewRating: rating, reviewTags: tags)
            enqueueProposal(prop)
            return OHToolOutcome(text: ohEncode(["status": "awaiting_form", "saved": false, "proposalId": prop.id.uuidString,
                                                "message": "复盘草稿已生成，需用户在原生表单中确认保存后才会写入这条记录。"]), reviewProposal: prop)

        default:
            return OHToolOutcome(text: ohEncode(["error": "unknown_tool", "tool": name]))
        }
    }

    // MARK: - Open MCP tool dispatcher (OpenHoyiToolRegistry names + scopes)
    func mcpToolDescriptors() -> [[String: Any]] { OHToolSchemas.mcpDescriptors() }

    func executeMCPTool(name: String, args: [String: Any], clientName: String) async -> OHToolOutcome {
        let scopeDisabled: (String) -> OHToolOutcome = { scope in
            OHToolOutcome(text: self.ohEncode(["error": "scope_disabled", "requiredScope": scope, "hint": "请在手机 OpenDATA → 设置 → Open MCP 中开启对应 Scope 授权"]))
        }

        switch name {
        // READ (always on)
        case "get_current_status":
            return OHToolOutcome(text: ohEncode(machineSnapshotDict()))
        case "get_machine_context":
            var d = machineSnapshotDict()
            d["autoReconnect"] = machine.autoReconnect
            d["heatingFullSpeed"] = machine.config.heatingModeFullSpeed
            d["waterAlarmEnabled"] = machine.config.waterAlarmEnabled
            return OHToolOutcome(text: ohEncode(d))
        case "list_extraction_history":
            let limit = min(max(ohArgInt(args, "limit", 10), 1), 50)
            let offset = min(max(ohArgInt(args, "offset", 0), 0), 500)
            let slice = offset < shots.count ? Array(shots[offset..<min(offset + limit, shots.count)]) : []
            return OHToolOutcome(text: ohEncode(["total": shots.count, "items": slice.map { shotBrief($0) }]))
        case "get_extraction_samples":
            guard let sid = args["shotId"] as? String, let uuid = UUID(uuidString: sid),
                  let shot = shots.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "shot_not_found"]))
            }
            return OHToolOutcome(text: ohEncode(samplesPayload(for: shot, maxPoints: ohArgInt(args, "maxPoints", 120))))
        case "get_shot_ai_review":
            guard let sid = args["shotId"] as? String, let uuid = UUID(uuidString: sid),
                  let shot = shots.first(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "shot_not_found"]))
            }
            return OHToolOutcome(text: ohEncode(["shotId": sid, "aiReview": (shot.aiReview.isEmpty ? NSNull() as Any : shot.aiReview as Any)]))
        case "get_brew_lifecycle_events":
            let sinceId = ohArgInt(args, "sinceId", 0)
            let limit = min(max(ohArgInt(args, "limit", 30), 1), 100)
            let matched = structuredEvents.filter { $0.id > sinceId }.prefix(limit).reversed()
            let iso = ISO8601DateFormatter()
            let items: [[String: Any]] = matched.map { ev in
                var d: [String: Any] = [
                    "id": ev.id, "type": ev.type, "timestamp": iso.string(from: ev.date),
                    "summary": ev.summary, "detail": ev.detail
                ]
                d["shotId"] = ev.shotId as Any? ?? NSNull()
                d["beanBatchId"] = ev.beanBatchId as Any? ?? NSNull()
                return d
            }
            var followUp: Any = NSNull()
            if let cand = shots.first(where: { !$0.isMock && !$0.profileName.contains("中断") && $0.tasteTags.isEmpty && $0.notes.isEmpty }) {
                followUp = ["shotId": cand.id.uuidString, "beanName": cand.beanName, "profileName": cand.profileName,
                            "suggestedQuestion": "刚喝完这杯「\(cand.beanName.isEmpty ? cand.profileName : cand.beanName)」口感如何？偏酸、偏苦、偏淡还是有涩感？告诉我就帮你记到复盘并给下杯微调建议。"] as [String: Any]
            }
            return OHToolOutcome(text: ohEncode(["events": items, "latestEventId": structuredEvents.first?.id ?? 0, "pendingTasteFollowUp": followUp]))
        case "bind_bean_default_curve":
            guard settings.mcpAllowWriteBeans else { return scopeDisabled("write:beans") }
            guard let bStr = args["batchId"] as? String, let uuid = UUID(uuidString: bStr),
                  let idx = beanBatches.firstIndex(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "bean_not_found"]))
            }
            let cStr = (args["curveId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if cStr.isEmpty {
                var b = beanBatches[idx]
                b.defaultCurveIdString = nil
                saveBeanBatch(b)
                return OHToolOutcome(text: ohEncode(["status": "unbound", "batchId": bStr]))
            }
            guard let curveUUID = UUID(uuidString: cStr), let curve = allProfiles.first(where: { $0.id == curveUUID }) else {
                return OHToolOutcome(text: ohEncode(["error": "curve_not_found"]))
            }
            var b = beanBatches[idx]
            b.defaultCurveIdString = curve.id.uuidString
            saveBeanBatch(b)
            return OHToolOutcome(text: ohEncode(["status": "bound", "batchId": bStr, "curveId": curve.id.uuidString, "curveName": curve.name]))

        case "list_recent_events":
            let limit = min(max(ohArgInt(args, "limit", 20), 1), 50)
            return OHToolOutcome(text: ohEncode(["events": Array(eventLog.prefix(limit))]))
        case "list_beans":
            return OHToolOutcome(text: ohEncode(["count": beanBatches.count, "beans": beanBatches.map { beanBrief($0) }]))
        case "get_bean_detail":
            guard let b = buildIDBean(args["batchId"] as? String) else { return OHToolOutcome(text: ohEncode(["error": "bean_not_found"])) }
            return OHToolOutcome(text: ohEncode(beanBrief(b)))
        case "list_bean_ledger":
            let limit = min(max(ohArgInt(args, "limit", 20), 1), 100)
            let arr: [[String: Any]] = beanLedger.prefix(limit).map { e in
                ["kind": e.kind, "batchName": e.batchName, "deltaGrams": e.deltaGrams, "note": e.note, "date": ISO8601DateFormatter().string(from: e.date)]
            }
            return OHToolOutcome(text: ohEncode(["count": arr.count, "ledger": arr]))
        case "list_curves":
            let offset = min(max(ohArgInt(args, "offset", 0), 0), 500)
            let limit = min(max(ohArgInt(args, "limit", 20), 1), 50)
            let all = allProfiles
            let slice = offset < all.count ? Array(all[offset..<min(offset + limit, all.count)]) : []
            return OHToolOutcome(text: ohEncode(["total": all.count, "curves": slice.map { curveBrief($0) }]))
        case "get_curve_document":
            guard let idStr = args["id"] as? String, let uuid = UUID(uuidString: idStr),
                  let p = allProfiles.first(where: { $0.id == uuid }) else { return OHToolOutcome(text: ohEncode(["error": "curve_not_found"])) }
            return OHToolOutcome(text: ohEncode(profileFullDict(p)))
        case "get_proposal_status":
            guard let idStr = args["proposalId"] as? String, let uuid = UUID(uuidString: idStr) else {
                return OHToolOutcome(text: ohEncode(["error": "invalid_proposalId"]))
            }
            let found = inboxProposals.contains { $0.id == uuid }
            return OHToolOutcome(text: ohEncode(["proposalId": idStr, "status": found ? "pending" : "resolved_or_dismissed"]))

        // PROPOSE scope
        case "propose_custom_curve", "propose_bean_entry", "propose_brew_review":
            guard settings.mcpAllowPropose else { return scopeDisabled("propose") }
            var outcome = await executeAITool(name: name, args: args, box: OHTurnBox())
            if let p = outcome.curveProposal ?? outcome.beanProposal ?? outcome.reviewProposal {
                // Re-tag source as external MCP client in inbox
                if let idx = inboxProposals.firstIndex(where: { $0.id == p.id }) {
                    inboxProposals[idx].source = "Open MCP · \(clientName)"
                    LocalStore.save(inboxProposals, file: "inbox_proposals.json")
                }
            }
            if outcome.curveProposal != nil || outcome.beanProposal != nil || outcome.reviewProposal != nil {
                let pid = (outcome.curveProposal?.id ?? outcome.beanProposal?.id ?? outcome.reviewProposal?.id)?.uuidString ?? ""
                outcome.text = ohEncode(["status": "queued_for_review", "saved": false, "proposalId": pid,
                                        "message": "已排队到 App 待确认提案收件箱，只有用户在 App 原生界面确认并保存后才会生效。"])
                // MCP transport only needs text response
                outcome.curveProposal = nil; outcome.beanProposal = nil; outcome.reviewProposal = nil
            }
            return outcome

        // WRITE_CURVES scope
        case "save_custom_curve":
            guard settings.mcpAllowWriteCurves else { return scopeDisabled("write:curves") }
            do {
                var p = try parseCurveDictionary(args)
                p.isAI = true
                let replaceExisting = (args["replace"] as? Bool) ?? false
                let existedBefore = userProfiles.contains(where: { $0.id == p.id })
                if existedBefore && !replaceExisting {
                    // M31 修复：未显式传 replace=true 绝不静默覆盖既有用户曲线，自动分配新 UUID 另存为副本
                    p.id = UUID()
                }
                saveUserProfile(p, select: false) // saveUserProfile gives presets a fresh UUID -> factory/presets immutable
                return OHToolOutcome(text: ohEncode(["status": "saved", "curveId": p.id.uuidString, "name": p.name,
                                                    "replacedExisting": existedBefore && replaceExisting,
                                                    "note": "仅保存到本机用户曲线库，未下发到咖啡机，未修改 A–D 预设；未传 replace=true 时不会覆盖既有同名/同 id 曲线。"]))
            } catch {
                return OHToolOutcome(text: ohEncode(["status": "rejected", "error": error.localizedDescription]))
            }

        // WRITE_NOTES scope
        case "update_brew_review":
            guard settings.mcpAllowWriteNotes else { return scopeDisabled("write:notes") }
            guard let sid = args["shotId"] as? String, let uuid = UUID(uuidString: sid),
                  shots.contains(where: { $0.id == uuid }) else {
                return OHToolOutcome(text: ohEncode(["error": "shot_not_found"]))
            }
            let notes = args["notes"] as? String
            let rating = args["rating"] as? Int ?? (args["rating"] as? NSNumber)?.intValue
            let tags = args["tasteTags"] as? [String]
            updateShotMeta(id: uuid, rating: rating, tags: tags, notes: notes)
            recordEvent("shot.updated", sid)
            return OHToolOutcome(text: ohEncode(["status": "updated", "shotId": sid]))

        // WRITE_BEANS scope
        case "upsert_bean_batch":
            guard settings.mcpAllowWriteBeans else { return scopeDisabled("write:beans") }
            // M31 修复：传了已有 batchId 时只合入本次显式提供的字段，未传字段保留原值（旧实现会把未传的余量/克重/烘焙度重置为默认值）
            if let idStr = args["batchId"] as? String, let uuid = UUID(uuidString: idStr),
               let existing = beanBatches.first(where: { $0.id == uuid }) {
                let merged = mergeBeanFields(existing, args: args)
                saveBeanBatch(merged)
                return OHToolOutcome(text: ohEncode(["status": "saved", "batchId": merged.id.uuidString, "mergedExisting": true]))
            }
            guard var b = buildBeanFromArgs(args) else { return OHToolOutcome(text: ohEncode(["error": "missing_name"])) }
            b.remainingGrams = min(max(ohArgDouble(args, "remainingGrams", b.remainingGrams), 0), 10000)
            saveBeanBatch(b)
            return OHToolOutcome(text: ohEncode(["status": "saved", "batchId": b.id.uuidString]))
        case "adjust_bean_stock":
            guard settings.mcpAllowWriteBeans else { return scopeDisabled("write:beans") }
            guard let idStr = args["batchId"] as? String, let uuid = UUID(uuidString: idStr),
                  beanBatches.contains(where: { $0.id == uuid }) else { return OHToolOutcome(text: ohEncode(["error": "bean_not_found"])) }
            var delta = ohArgDouble(args, "deltaGrams", 0)
            if (args["mode"] as? String) == "consume" { delta = -abs(delta) }
            guard delta.isFinite, delta != 0, abs(delta) <= 5000 else {
                return OHToolOutcome(text: ohEncode(["error": "invalid_deltaGrams", "message": "deltaGrams 必须为 ±5000g 内的有限非零数值"]))
            }
            adjustBeanStock(id: uuid, delta: delta, note: "Open MCP 调整")
            return OHToolOutcome(text: ohEncode(["status": "adjusted", "deltaGrams": delta]))
        case "set_prepared_dose":
            guard settings.mcpAllowWriteBeans else { return scopeDisabled("write:beans") }
            if let idStr = args["batchId"] as? String, !idStr.isEmpty {
                guard let b = buildIDBean(idStr) else { return OHToolOutcome(text: ohEncode(["error": "bean_not_found"])) }
                prepareBean(b, doseG: ohArgDouble(args, "doseGrams", b.doseGrams), applyCurveSelection: false)
            } else {
                prepareBean(nil, applyCurveSelection: false)
            }
            return OHToolOutcome(text: ohEncode(["status": "ok", "preparedDoseG": settings.preparedDoseG]))

        // Link disconnect (never brew start/stop or heating)
        case "disconnect_device":
            guard settings.mcpAllowDisconnect else { return scopeDisabled("disconnect") }
            // H4 修复：萃取运行或自由手滑过渡中拒绝远程断开蓝牙（避免切断 App 到量停泵/按秒停泵安全监督链）
            let brewActive = machine.litaFreeSessionLive || machine.isFreeModeTransitioning ||
                BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive)
            guard !brewActive else {
                return OHToolOutcome(text: ohEncode(["status": "refused", "error": "brew_in_progress",
                                                    "message": "萃取/手滑运行或过渡中禁止远程断开连接；如需停止请用户在 App 或机身上手动停止并结束会话后再断开。"]))
            }
            machine.disconnect()
            return OHToolOutcome(text: ohEncode(["status": "disconnect_requested"]))

        default:
            return OHToolOutcome(text: ohEncode(["error": "tool_not_allowed", "tool": name,
                                                "message": "Open MCP 不提供启动/停止萃取或修改锅炉加热的工具。"]))
        }
    }

    private func buildIDBean(_ idStr: String?) -> BeanBatch? {
        guard let idStr, let uuid = UUID(uuidString: idStr) else { return nil }
        return beanBatches.first { $0.id == uuid }
    }
}
