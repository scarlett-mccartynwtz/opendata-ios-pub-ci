import XCTest
@testable import OpenDATACore

final class V080FeatureTests: XCTestCase {

    private func makeShot(name: String, isMock: Bool = false, duration: Double = 28, dose: Double = 18,
                          yield: Double = 36, peakP: Double = 9.2, profile: BrewProfile? = nil) -> ShotRecord {
        let p = profile ?? BrewProfile(name: name, notes: "", roastTag: "中烘", brewTempC: 92,
                                       finishKind: .weight, finishValue: 36,
                                       stages: [BrewStage(label: "主萃", duration: 25, priority: .pressure, pressure: 9)])
        return ShotRecord(startedAt: Date().addingTimeInterval(-duration), endedAt: Date(), profileId: p.id, profileName: name,
                          profileSnapshot: p, beanName: "测试耶加", doseG: dose, targetYieldG: 36,
                          measuredYieldG: yield, durationS: duration, peakPressure: peakP, avgPressure: 8.0, peakFlow: 4.0,
                          samples: [], tasteTags: [], rating: 0, notes: "", aiReview: "", isMock: isMock)
    }

    // MARK: ① 自动扣豆：有效出杯扣，冲洗/中断/极短/mock 绝不误扣

    func testBrewConsumptionOnlyDeductsValidShots() {
        XCTAssertTrue(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "经典变压浓缩")))
        XCTAssertEqual(BrewConsumptionLogic.doseToDeduct(shot: makeShot(name: "浓缩", dose: 18)), 18, accuracy: 0.01)

        // 冲洗 / 清洗 / 取消 / 中断 / mock 绝不扣豆
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "自动冲洗冲水", duration: 20, peakP: 1.2)))
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "清洗管道", duration: 30, peakP: 3)))
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "经典变压浓缩（蓝牙断连中断）")))
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "手动萃取", duration: 5.0, yield: 30)))
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "经典变压浓缩", isMock: true)))

        // 无压力纯放水（即使时间长、液重多）不扣
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "放水", duration: 30, yield: 120, peakP: 0.8)))
        // 无秤纯时间兜底：>=15s 且压力达标才扣
        XCTAssertTrue(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "变压浓缩", duration: 24, yield: 0, peakP: 9)))

        // 手冲 SEQ：出杯判定看液重与时长，不要求意式高压
        let seqP = PourOverSEQLogic.buildProfile(name: "浅烘五段手冲", doseG: 15, mode: "machine",
                                                 steps: [PourOverStepSpec(label: "闷蒸", volumeMl: 45, temperatureC: 93, flowMlS: 3, restAfterSeconds: 30),
                                                         PourOverStepSpec(label: "二段", volumeMl: 150, temperatureC: 92, flowMlS: 4, restAfterSeconds: 0)])
        XCTAssertTrue(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "浅烘五段手冲", duration: 130, dose: 15, yield: 225, peakP: 0.9, profile: seqP)))
        XCTAssertFalse(BrewConsumptionLogic.shouldDeduct(shot: makeShot(name: "手冲闷蒸测试", duration: 10, dose: 15, yield: 45, peakP: 0.5, profile: seqP)))
    }

    // MARK: ② 口感调参建议与微调副本

    func testDialInAdviceAndAdjustedProfile() {
        let sour = DialInAdvisor.advice(tags: ["偏酸"], baseTempC: 90)
        XCTAssertNotNil(sour)
        XCTAssertGreaterThan(sour?.suggestedTempDeltaC ?? 0, 0, "偏酸应建议升水温或提萃取效率")

        let bitter = DialInAdvisor.advice(tags: ["偏苦", "发涩"], baseTempC: 93)
        XCTAssertNotNil(bitter)
        XCTAssertLessThan(bitter?.suggestedTempDeltaC ?? 0, 0, "偏苦发涩应建议降温/降压")

        XCTAssertNil(DialInAdvisor.advice(tags: ["均衡好喝"], baseTempC: 92))

        let base = PourOverSEQLogic.buildProfile(name: "基础手冲", doseG: 15, mode: "guide",
                                                 steps: [PourOverStepSpec(label: "A", volumeMl: 40, temperatureC: 98, flowMlS: 4, restAfterSeconds: 20),
                                                         PourOverStepSpec(label: "B", volumeMl: 80, temperatureC: 96, flowMlS: 4, restAfterSeconds: 0)])
        let advice = DialInAdvisor.advice(tags: ["偏酸"], baseTempC: base.brewTempC)!
        let adj = DialInAdvisor.adjustedProfile(base: base, advice: advice)
        XCTAssertNotEqual(adj.id, base.id, "微调必须另存副本，绝不覆盖原曲线 id")
        XCTAssertEqual(base.brewTempC, 98, "原曲线不被改动")
        XCTAssertTrue((80...105).contains(adj.brewTempC))
        let temps = adj.stages.map { Int($0.tempC ?? Double(adj.brewTempC)) }
        if temps.count >= 2 {
            for i in 1..<temps.count { XCTAssertLessThanOrEqual(abs(temps[i] - temps[i-1]), 5) }
        }
    }

    // MARK: ③ #365 秤自动去皮增强（硬件失败软件兜底判定数学 + 后放杯阶跃识别）

    func testCupPlacementAutoTareDetection() {
        let brewStart = Date(timeIntervalSince1970: 10_000)
        // 开萃 4.2 秒（在 15s 窗口内），dt=0.3s，从 4g 突增到 205g（放了一只 200g 杯子）
        let t0 = brewStart.addingTimeInterval(4.2)
        let t1 = t0.addingTimeInterval(0.3)
        XCTAssertTrue(ScaleAutoTareLogic.shouldAutoZeroForCupPlacement(prevWeight: 4, prevAt: t0, currentWeight: 205, currentAt: t1, brewStartAt: brewStart))

        // 正常咖啡液增量（0.3s 涨 3g）绝不触发
        XCTAssertFalse(ScaleAutoTareLogic.shouldAutoZeroForCupPlacement(prevWeight: 10, prevAt: t0, currentWeight: 13, currentAt: t1, brewStartAt: brewStart))

        // 超过 15s 窗口后放重物不触发（保护正常出杯）
        let late0 = brewStart.addingTimeInterval(20)
        let late1 = late0.addingTimeInterval(0.3)
        XCTAssertFalse(ScaleAutoTareLogic.shouldAutoZeroForCupPlacement(prevWeight: 5, prevAt: late0, currentWeight: 210, currentAt: late1, brewStartAt: brewStart))

        // 间隔 dt > 0.9s 不触发
        let slow0 = brewStart.addingTimeInterval(3)
        let slow1 = slow0.addingTimeInterval(2.5)
        XCTAssertFalse(ScaleAutoTareLogic.shouldAutoZeroForCupPlacement(prevWeight: 5, prevAt: slow0, currentWeight: 210, currentAt: slow1, brewStartAt: brewStart))
    }

    // MARK: ④ 手冲 SEQ 逻辑与 xBloom 解析

    func testPourOverSEQStartersAndRoundTrip() {
        XCTAssertEqual(PourOverSEQLogic.starterProfiles.count, 6)
        for p in PourOverSEQLogic.starterProfiles {
            let steps = PourOverSEQLogic.steps(from: p)
            XCTAssertFalse(steps.isEmpty)
            XCTAssertLessThanOrEqual(steps.count, 10)
            XCTAssertTrue(PourOverSEQLogic.validationIssues(steps: steps).isEmpty, "\(p.name) 模板不合法: \(PourOverSEQLogic.validationIssues(steps: steps))")
            XCTAssertEqual(p.stages.last?.waitAfter, 0)
            XCTAssertTrue((80...105).contains(p.brewTempC))

            // 往返一致（水量与水温）
            let rebuilt = PourOverSEQLogic.buildProfile(name: p.name, doseG: 15, mode: "machine", steps: steps)
            let steps2 = PourOverSEQLogic.steps(from: rebuilt)
            XCTAssertEqual(steps.map { $0.volumeMl }, steps2.map { $0.volumeMl })
            XCTAssertEqual(steps.map { $0.temperatureC }, steps2.map { $0.temperatureC })
        }

        let sm = PourOverSEQLogic.smoothTemperatures([96, 80, 104])
        XCTAssertTrue(sm.changed)
        for i in 1..<sm.temps.count { XCTAssertLessThanOrEqual(abs(sm.temps[i] - sm.temps[i-1]), PourOverSEQLogic.maxAdjacentTempDiffC) }

        // 11 段被拒绝
        let many = (0..<11).map { i in PourOverStepSpec(label: "\(i)", volumeMl: 30, temperatureC: 92, flowMlS: 4, restAfterSeconds: 5) }
        XCTAssertFalse(PourOverSEQLogic.validationIssues(steps: many).isEmpty)
    }

    func testXBloomLinkParserAndJSONMapping() {
        // 混杂分享文案中的链接提取
        let text1 = "我的冠军手冲配方分享给你！https://share-h5.xbloom.com/shareRecipe?id=AbC_12345 复制后打开 xBloom 查看"
        guard case .shareId(let sid1, let cn1)? = XBloomLinkParser.parse(text1) else { return XCTFail("应解析出 shareId") }
        XCTAssertEqual(sid1, "AbC_12345")
        XCTAssertFalse(cn1)

        let text2 = "https://share-h5.xbloomcoffee.cn/share?from=app&id=cnRec999"
        guard case .shareId(let sid2, let cn2)? = XBloomLinkParser.parse(text2) else { return XCTFail("应解析中国站链接") }
        XCTAssertEqual(sid2, "cnRec999")
        XCTAssertTrue(cn2)

        guard case .collectiveId(let cid)? = XBloomLinkParser.parse("看看这个 https://collective.xbloom.com/recipe/778899") else { return XCTFail("应解析 collective id") }
        XCTAssertEqual(cid, 778899)

        // 非官方域名拒绝（防钓鱼）
        XCTAssertNil(XBloomLinkParser.parse("https://evilxbloom.com/?id=hack123"))
        XCTAssertNil(XBloomLinkParser.parse("https://example.com/?id=hack123"))
        XCTAssertNil(XBloomLinkParser.parse("随便一段没有链接的文字"))

        // JSON 映射（构造 xBloom RecipeDetail 接口响应）
        let json: [String: Any] = [
            "result": "success",
            "recipeVo": [
                "theName": "肯尼亚 AA 手冲",
                "cupType": 2,
                "dose": 15,
                "pourCount": 3,
                "isEnableBypassWater": 1,
                "bypassVolume": 25,
                "bypassTemp": 85,
                "pourList": [
                    ["theName": "闷蒸", "volume": 45, "temperature": 95, "flowRate": 3.5, "pausing": 30, "pattern": 2],
                    ["theName": "中段", "volume": 90, "temperature": 90, "flowRate": 4.2, "pausing": 20, "pattern": 2],
                    ["theName": "尾段", "volume": 90, "temperature": 88, "flowRate": 4.0, "pausing": 0, "pattern": 2]
                ]
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        let imported = try! XBloomImporter.mapRecipeDetailData(data)
        XCTAssertEqual(imported.doseG, 15)
        XCTAssertEqual(imported.bypassVolumeMl, 25)
        XCTAssertEqual(imported.profile.stages.count, 3)
        let st = PourOverSEQLogic.steps(from: imported.profile)
        XCTAssertEqual(st.map { $0.volumeMl }, [45, 90, 90])
        XCTAssertEqual(st.map { $0.temperatureC }, [95, 90, 88], "原温差 5°C 不触发平滑改写")
        XCTAssertTrue(imported.notices.contains { $0.contains("旁路") || $0.contains("兑入") || $0.lowercased().contains("bypass") || $0.contains("25") })

        // 茶配方拒绝
        var tea = json
        tea["recipeVo"] = ["cupType": 4, "pourList": []]
        let teaData = try! JSONSerialization.data(withJSONObject: tea)
        XCTAssertThrowsError(try XBloomImporter.mapRecipeDetailData(teaData)) { err in
            guard case XBloomImportError.unsupportedTea = err else { return XCTFail("应抛 unsupportedTea") }
        }

        // 超温差自动平滑提示
        var hot = json
        tea.removeAll()
        var vo = json["recipeVo"] as! [String: Any]
        vo["pourList"] = [
            ["volume": 40, "temperature": 98, "flowRate": 4, "pausing": 25],
            ["volume": 80, "temperature": 80, "flowRate": 4, "pausing": 10]
        ]
        hot["recipeVo"] = vo
        _ = tea
        let hotData = try! JSONSerialization.data(withJSONObject: hot)
        let hotImp = try! XBloomImporter.mapRecipeDetailData(hotData)
        let ht = PourOverSEQLogic.steps(from: hotImp.profile).map { $0.temperatureC }
        XCTAssertLessThanOrEqual(abs(ht[1] - ht[0]), 5)
        XCTAssertTrue(hotImp.notices.contains { $0.contains("平滑") })
    }

    // MARK: ⑤ ESC/POS 热敏编码字节级测试

    func testEscPosRasterPackingAndBands() {
        // 16x2 像素：白图 0 字节，全黑每行 2 个 0xFF
        let white = [UInt32](repeating: 0xFFFFFFFF, count: 32)
        let whitePacked = EscPosThermalEncoder.packMonochromeRaster(argb: white, width: 16, height: 2)
        XCTAssertEqual(whitePacked, [0x00, 0x00, 0x00, 0x00])

        var black = white
        black[0] = 0xFF000000 // 第一行最左像素纯黑 -> MSB (bit 7) 置 1 -> 0x80
        black[15] = 0xFF000000 // 第一行最右像素 -> 第二字节最低位 0x01
        let blackPacked = EscPosThermalEncoder.packMonochromeRaster(argb: black, width: 16, height: 2)
        XCTAssertEqual(blackPacked, [0x80, 0x01, 0x00, 0x00])

        // 长图自动分带（高 400，band=192 -> 192+192+16 = 3 个 GS v 0）
        let raster = [UInt8](repeating: 0xAA, count: 48 * 400)
        let chunks = EscPosThermalEncoder.encodeEscPosJob(raster: raster, widthDots: 384, heightDots: 400, feedLines: 3, autoCut: true, maxBandRows: 192)
        let allBytes = chunks.reduce(Data()) { $0 + $1 }
        let arr = Array(allBytes)
        XCTAssertEqual(Array(arr.prefix(2)), [0x1B, 0x40], "必须以 ESC @ 初始化开头")
        // 统计 1D 76 30 00 出现次数 == 3
        var bandCount = 0
        var i = 0
        while i + 4 <= arr.count {
            if arr[i] == 0x1D && arr[i+1] == 0x76 && arr[i+2] == 0x30 && arr[i+3] == 0x00 { bandCount += 1; i += 4 }
            else { i += 1 }
        }
        XCTAssertEqual(bandCount, 3, "400 行按 192 行分带应拆成 3 个光栅块")

        // 顺时针旋转 2x3 -> 3x2
        let r = EscPosThermalEncoder.rotate90Clockwise(argb: [1, 2, 3, 4, 5, 6], width: 2, height: 3)
        XCTAssertEqual(r.width, 3)
        XCTAssertEqual(r.height, 2)
        // 原 (0,2)=5 旋转后到 (0,0)? 顺时针 (x,y)->(h-1-y, x)：原(0,2)->新(0,0)，原值是 index 4 -> 5
        XCTAssertEqual(r.pixels[0], 5)
    }

    // MARK: ⑥ 硕方 T50 帧协议 / 打包 / 重组 / 状态解析

    func testSupvanT50CodecFramesAndPacking() {
        let f = SupvanT50Codec.buildCommandFrame(cmd: SupvanT50Codec.cmdInquirySta, param1: 0x1234, param2: 0x0056)
        XCTAssertEqual(f.count, 16)
        XCTAssertEqual(f[0], 0x7E)
        XCTAssertEqual(f[1], 0x5A)
        XCTAssertEqual(f[7], UInt8(SupvanT50Codec.cmdInquirySta))
        XCTAssertEqual(Int(f[12]), 0x34)
        XCTAssertEqual(Int(f[13]), 0x12)
        let chk = SupvanT50Codec.checksum16(Array(f), from: 10, to: 16)
        XCTAssertEqual(Int(f[8]) | (Int(f[9]) << 8), chk)

        // FrameAccumulator：前缀噪声 + 两帧跨块碎片 + 同块粘连重组
        var acc = SupvanT50Codec.FrameAccumulator()
        let fA = Array(SupvanT50Codec.buildCommandFrame(cmd: SupvanT50Codec.cmdInquirySta))
        let fB = Array(SupvanT50Codec.buildCommandFrame(cmd: SupvanT50Codec.cmdBufFull, param1: 128, param2: 9))
        let stream = [UInt8]([0x99, 0x00, 0x7E]) + fA + fB // 注意 0x7E 噪声单字节可能在重组时被当成包头半截，用 0x99 单独喂避免干扰真实 7E 5A
        var acc2 = SupvanT50Codec.FrameAccumulator()
        _ = stream // 用受控流测试分片
        let cleanStream = [0x99, 0x11] + fA + fB
        var out: [Data] = []
        // 按 5 字节小片切碎投喂（每片截断任意位置）
        var pos = 0
        while pos < cleanStream.count {
            let end = min(pos + 5, cleanStream.count)
            out.append(contentsOf: acc2.push(Array(cleanStream[pos..<end])))
            pos = end
        }
        XCTAssertEqual(out.count, 2, "跨分片与噪声下应重组出 2 个完整帧")
        XCTAssertEqual(out[0], Data(fA))
        XCTAssertEqual(out[1], Data(fB))
        _ = acc

        // 状态回包解析：构造 28 字节合法应答，设置 coverOpen (b2 bit3 = frame[16] bit3) 与 labelEnd (b0 bit2 = frame[14] bit2)
        var sta = Array(SupvanT50Codec.buildCommandFrame(cmd: SupvanT50Codec.cmdInquirySta)) + [UInt8](repeating: 0, count: 12)
        sta[14] = 0x04 // labelEnd
        sta[16] = 0x08 // coverOpen
        let staData = Data(sta)
        XCTAssertTrue(SupvanT50Codec.validateResponse(staData, expectedCmd: SupvanT50Codec.cmdInquirySta))
        let s = SupvanT50Codec.parseStatusFrame(staData)
        XCTAssertNotNil(s)
        XCTAssertTrue(s?.labelEnd == true)
        XCTAssertTrue(s?.coverOpen == true)
        XCTAssertNotNil(s?.blockingErrorText(allowNoChipRw: false))

        // 列优先打包：width=8,height=4,headWidthDots=384 -> bpl=48, feedColumns=4, data.count=192
        let px = [UInt32](repeating: 0xFFFFFFFF, count: 8 * 4)
        let packed = SupvanT50Codec.packColumnMajor(argb: px, width: 8, height: 4)
        XCTAssertEqual(packed.bytesPerLine, 48)
        XCTAssertEqual(packed.feedColumns, 4)
        XCTAssertEqual(packed.data.count, 4 * 48)
        XCTAssertTrue(packed.data.allSatisfy { $0 == 0 }, "纯白图像不应有点")

        // 数据分片：1000B payload -> 每帧 <=512B，拼回有效载荷校验（验证帧头 magic）
        let payload = (0..<1000).map { UInt8($0 % 251) }
        let frames = SupvanT50Codec.buildDataFrames(payload: payload)
        XCTAssertGreaterThan(frames.count, 1)
        XCTAssertTrue(frames.allSatisfy { $0.count <= SupvanT50Codec.dataFrameLen && $0[0] == 0x7E && $0[1] == 0x5A })
    }

    // MARK: ⑦ 生命周期事件 Codable

    func testBrewLifecycleEventCodable() {
        let ev = BrewLifecycleEvent(id: 42, type: "extraction.completed", summary: "耶加雪菲 · 出液 36g", shotId: UUID().uuidString, beanBatchId: UUID().uuidString, detail: ["doseG": "18"])
        let enc = JSONEncoder()
        let data = try! enc.encode(ev)
        let dec = try! JSONDecoder().decode(BrewLifecycleEvent.self, from: data)
        XCTAssertEqual(dec.id, 42)
        XCTAssertEqual(dec.type, "extraction.completed")
        XCTAssertEqual(dec.detail["doseG"], "18")
    }

    // MARK: ⑧ SupvanLZMA1：真实 LZMA1EXT（无 EOPM）编码 + 严格解码自检 + 13B .lzma 头验证

    func testSupvanLZMA1VerifiedCompressionOnMac() throws {
        XCTAssertTrue(SupvanLZMA1.isRuntimeAvailable, "macOS 15 CI 系统必须提供 liblzma raw LZMA1EXT 接口")
        guard SupvanLZMA1.isRuntimeAvailable else { return }

        // 构造两页打印缓冲（模拟黑白文字/曲线位图块，含大量 0x00 和 0xFF 重复纹理，可压缩比高）
        var buf: [UInt8] = []
        for i in 0..<4096 {
            buf.append(i % 64 < 56 ? 0x00 : 0xFF)
        }
        let second = (0..<2048).map { UInt8(($0 * 37) % 19) }

        let compressedPage = SupvanLZMA1.compressPage(buffers: [buf, second], maxGroupBuffers: 2)
        XCTAssertNotNil(compressedPage, "compressPage 必须返回经严格自检解码通过的分块结果")
        XCTAssertFalse(compressedPage?.blocks.isEmpty ?? true)
        XCTAssertGreaterThan(compressedPage?.speed ?? 0, 0)
        for block in compressedPage?.blocks ?? [] {
            XCTAssertFalse(block.isEmpty)
            XCTAssertLessThanOrEqual(block.count, SupvanT50Codec.maxCompressedBlock)
        }

        // 单独验证 encodeVerifiedRawPayload 非空且比原文小（重复纹理）
        let rawPayload = try XCTUnwrap(SupvanLZMA1.encodeVerifiedRawPayload(buf))
        XCTAssertGreaterThan(rawPayload.count, 0)
        XCTAssertLessThan(rawPayload.count, buf.count, "规律位图压缩后应明显变小")

        // .lzma 13 字节完整头验证：0x5D props + dictSize 8192 LE + 精确未压缩长度 LE64
        let alone = try XCTUnwrap(SupvanLZMA1.compressAlone(buf))
        XCTAssertGreaterThan(alone.count, 13)
        XCTAssertEqual(alone[0], 0x5D, ".lzma 默认 lc=3 lp=0 pb=2 props 字节应为 0x5D")
        let dict = UInt32(alone[1]) | (UInt32(alone[2]) << 8) | (UInt32(alone[3]) << 16) | (UInt32(alone[4]) << 24)
        XCTAssertEqual(dict, 8192)
        var sizeLE: UInt64 = 0
        for i in 0..<8 { sizeLE |= UInt64(alone[5 + i]) << UInt64(i * 8) }
        XCTAssertEqual(sizeLE, UInt64(buf.count), "exact size 头必须等于原始字节数，与解码自检一致")

        // 多页超长输入分组（> maxGroupBuffers）也会合并为安全块数且不丢块
        let buffers = (0..<10).map { idx -> [UInt8] in
            (0..<4096).map { UInt8(($0 + idx * 3) % 41 == 0 ? 0xFF : 0x00) }
        }
        let grouped = try XCTUnwrap(SupvanLZMA1.compressPage(buffers: buffers, maxGroupBuffers: 3))
        XCTAssertLessThanOrEqual(grouped.blocks.count, 4)
        XCTAssertGreaterThan(grouped.speed, 0)
    }
}
