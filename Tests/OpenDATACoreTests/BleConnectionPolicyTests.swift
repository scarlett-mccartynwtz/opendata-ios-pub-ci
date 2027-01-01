import XCTest
@testable import OpenDATACore

final class BleConnectionPolicyTests: XCTestCase {

    private func fc03Frame(words: [UInt16], unit: UInt8 = WDG.unitId) -> Data {
        var body: [UInt8] = [unit, 0x03, UInt8(words.count * 2)]
        for w in words {
            body.append(UInt8((w >> 8) & 0xFF))
            body.append(UInt8(w & 0xFF))
        }
        return ModbusCodec.appendCRC(body)
    }

    // MARK: - 蓝牙状态排队与即时错误

    func testUnknownAndResettingDeferInsteadOfFailingImmediately() {
        XCTAssertTrue(BleConnectionPolicy.shouldDeferForPowerOn(.unknown))
        XCTAssertTrue(BleConnectionPolicy.shouldDeferForPowerOn(.resetting))
        XCTAssertFalse(BleConnectionPolicy.shouldDeferForPowerOn(.poweredOn))
        XCTAssertFalse(BleConnectionPolicy.shouldDeferForPowerOn(.poweredOff))

        // 过渡态不返回立即错误，配合传输层排队等 .poweredOn 自动补执行，不再抛出「蓝牙初始化中」
        XCTAssertNil(BleConnectionPolicy.immediateError(for: .unknown))
        XCTAssertNil(BleConnectionPolicy.immediateError(for: .resetting))
        XCTAssertNil(BleConnectionPolicy.immediateError(for: .poweredOn))
    }

    func testPowerOffAndUnauthorizedReportImmediatelyWithActionableMessage() {
        XCTAssertEqual(BleConnectionPolicy.immediateError(for: .poweredOff), "请开启手机蓝牙")
        XCTAssertTrue(BleConnectionPolicy.immediateError(for: .unauthorized)?.contains("权限") == true)
        XCTAssertEqual(BleConnectionPolicy.immediateError(for: .unsupported), "本设备不支持 BLE")
        XCTAssertTrue(BleConnectionPolicy.powerWaitTimeoutError(for: .unknown).contains("蓝牙"))
    }

    // MARK: - 过渡态横幅清理边界（绝不清业务与安全告警）

    func testTransientBannerCleanupNeverClearsSafetyOrBusinessAlarms() {
        XCTAssertTrue(BleConnectionPolicy.isTransientBleBanner("蓝牙初始化中"))
        XCTAssertTrue(BleConnectionPolicy.isTransientBleBanner("蓝牙重置中"))
        XCTAssertTrue(BleConnectionPolicy.isTransientBleBanner("请开启手机蓝牙"))
        XCTAssertTrue(BleConnectionPolicy.isTransientBleBanner("正在扫描找回上次的咖啡机…"))
        XCTAssertTrue(BleConnectionPolicy.isTransientBleBanner("系统缓存中未找到该设备，请点重新扫描后再连接"))

        XCTAssertFalse(BleConnectionPolicy.isTransientBleBanner(nil))
        XCTAssertFalse(BleConnectionPolicy.isTransientBleBanner(""))
        XCTAssertFalse(BleConnectionPolicy.isTransientBleBanner("自动停泵指令未确认（第 2 次），正在重试！请准备按机身停止键！"))
        XCTAssertFalse(BleConnectionPolicy.isTransientBleBanner("机器握手未响应，正在自动重试（1/2）…"))
        XCTAssertFalse(BleConnectionPolicy.isTransientBleBanner("蓝牙已连上但机器未回复 Modbus 数据：请彻底退出温豆季官方 App（含后台卡片）后重连"))
    }

    // MARK: - 广播找回匹配

    func testReconnectTargetMatchByMACOrExactNameNeverBlindMatches() {
        XCTAssertTrue(BleConnectionPolicy.matchesReconnectTarget(
            discoveredName: "WDG_Data_AABBCCDDEEFF", targetName: "OLD_NAME", targetMAC: "aa:bb:cc:dd:ee:ff"))
        XCTAssertTrue(BleConnectionPolicy.matchesReconnectTarget(
            discoveredName: "LITA_BA_112233445566", targetName: "", targetMAC: "11:22:33:44:55:66"))
        XCTAssertTrue(BleConnectionPolicy.matchesReconnectTarget(
            discoveredName: "Wendougee_001122", targetName: "Wendougee_001122", targetMAC: ""))

        // 不同机器且名称不同绝不匹配
        XCTAssertFalse(BleConnectionPolicy.matchesReconnectTarget(
            discoveredName: "WDG_Data_AABBCCDDEE00", targetName: "Wendougee_001122", targetMAC: "AA:BB:CC:DD:EE:FF"))
        // 空目标名且无 MAC 不盲目匹配
        XCTAssertFalse(BleConnectionPolicy.matchesReconnectTarget(
            discoveredName: "WDG_Data_123456", targetName: "", targetMAC: ""))
    }

    // MARK: - 自动重连最小握手窗口（不再 4 秒打断握手）

    func testReconnectNeverInterruptsActiveHandshakeAtFourOrTenSeconds() {
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: true, isReady: true, linkInProgress: false, elapsedInAttempt: 2, attempt: 1), .done)

        // 旧版 bug：第 4 秒 GATT 仍在连接中就被下一轮 connect / startScan 拆掉
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: false, isReady: false, linkInProgress: true, elapsedInAttempt: 4, attempt: 1), .waitMore)

        // GATT 已连上、Modbus refreshConfig 握手进行中（isConnected=true, isReady=false）第 10 秒也不能打断
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: true, isReady: false, linkInProgress: true, elapsedInAttempt: 10, attempt: 1), .waitMore)
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: true, isReady: false, linkInProgress: false, elapsedInAttempt: 10, attempt: 1), .waitMore)

        // 超过最小窗口仍未就绪才推进下一轮
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: false, isReady: false, linkInProgress: true, elapsedInAttempt: 18, attempt: 1), .nextAttempt)
        // 底层已完全空闲失败则快速进入下一轮（至少留 2s 排队缓冲）
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: false, isReady: false, linkInProgress: false, elapsedInAttempt: 1, attempt: 1), .waitMore)
        XCTAssertEqual(BleConnectionPolicy.reconnectStep(
            isConnected: false, isReady: false, linkInProgress: false, elapsedInAttempt: 3, attempt: 1), .nextAttempt)
    }

    // MARK: - 电子秤后台自动重连让路边界

    func testScaleBackgroundYieldOnlyForBackgroundAutoConnect() {
        // 咖啡机扫描或连接中 → 秤后台自动连接让路
        XCTAssertTrue(BleConnectionPolicy.shouldPauseScaleBackgroundAutoConnect(
            machineIsScanning: true, machineLinkBusy: false, scaleIsConnected: false, scaleIsManualConnecting: false))
        XCTAssertTrue(BleConnectionPolicy.shouldPauseScaleBackgroundAutoConnect(
            machineIsScanning: false, machineLinkBusy: true, scaleIsConnected: false, scaleIsManualConnecting: false))

        // 用户手动连秤 → 不暂停；已连好的秤 → 绝不断开
        XCTAssertFalse(BleConnectionPolicy.shouldPauseScaleBackgroundAutoConnect(
            machineIsScanning: true, machineLinkBusy: true, scaleIsConnected: false, scaleIsManualConnecting: true))
        XCTAssertFalse(BleConnectionPolicy.shouldPauseScaleBackgroundAutoConnect(
            machineIsScanning: true, machineLinkBusy: true, scaleIsConnected: true, scaleIsManualConnecting: false))

        // 咖啡机空闲 → 秤自动重连正常工作
        XCTAssertFalse(BleConnectionPolicy.shouldPauseScaleBackgroundAutoConnect(
            machineIsScanning: false, machineLinkBusy: false, scaleIsConnected: false, scaleIsManualConnecting: false))
    }

    func testAutoConnectNeverReentersWhileConnectingOrReady() {
        // 完全空闲且开启自动连接：允许发起
        XCTAssertTrue(BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: false, isReady: false, linkInProgress: false, hasPendingWork: false, autoReconnect: true))
        // 已连接/已就绪/GATT 连接中/有排队任务/用户关闭自动重连：一律拒绝重入，绝不打断握手
        XCTAssertFalse(BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: true, isReady: true, linkInProgress: true, hasPendingWork: false, autoReconnect: true))
        XCTAssertFalse(BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: false, isReady: false, linkInProgress: true, hasPendingWork: false, autoReconnect: true))
        XCTAssertFalse(BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: false, isReady: false, linkInProgress: false, hasPendingWork: true, autoReconnect: true))
        XCTAssertFalse(BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: false, isReady: false, linkInProgress: false, hasPendingWork: false, autoReconnect: false))
    }

    // MARK: - LITA 提示文案诚实性

    func testUncertainModelHintRemovesFalseFirmwarePromise() {
        XCTAssertFalse(BleConnectionPolicy.uncertainModelHint.contains("连接后按固件核对"))
        XCTAssertTrue(BleConnectionPolicy.uncertainModelHint.contains("右侧胶囊"))
    }

    // MARK: - 参数区 Modbus 握手兼容（LITA / 扩展固件多回字不再超时断连）+ 防串包

    func testConfigBlockHandshakeAcceptsExtendedWordCountButSingleReadsStayStrict() throws {
        let cfgReq = try ModbusCodec.readHolding(address: WDG.configBase, count: WDG.configCount)
        var baseWords = Array(repeating: UInt16(0), count: 37)
        baseWords[9] = 930 // 93.0°C 设定温度

        // 标准 37 字（74B）正常握手
        let normal37 = fc03Frame(words: baseWords)
        XCTAssertTrue(ModbusCodec.matchesResponse(normal37, request: cfgReq, expectedFC: 0x03))
        XCTAssertEqual(try ModbusCodec.parseConfig(normal37).brewTempTarget, 930)

        // 扩展固件多回 2 字（39 字 = 78B）：matchesResponse 放行，parseConfig 前 37 字正常解析
        let ext39 = fc03Frame(words: baseWords + [UInt16(1), UInt16(2)])
        XCTAssertTrue(ModbusCodec.matchesResponse(ext39, request: cfgReq, expectedFC: 0x03))
        XCTAssertEqual(try ModbusCodec.parseConfig(ext39).brewTempTarget, 930)

        // 字数不足（35 字）与奇数字节异常包（byteCount=73 且总长恰好 78B、CRC 合法）一律拒绝
        XCTAssertFalse(ModbusCodec.matchesResponse(fc03Frame(words: Array(baseWords.prefix(35))), request: cfgReq, expectedFC: 0x03))
        let oddBody: [UInt8] = [WDG.unitId, 0x03, 73] + Array(repeating: UInt8(0), count: 73)
        let oddValidCRC = ModbusCodec.appendCRC(oddBody)
        XCTAssertEqual(oddValidCRC.count, 78)
        XCTAssertTrue(ModbusCodec.verifyCRC(oddValidCRC))
        XCTAssertFalse(ModbusCodec.matchesResponse(oddValidCRC, request: cfgReq, expectedFC: 0x03))

        // 单寄存器读（如缺水报警寄存器 396）必须严格 2 字节匹配：
        // 迟到的 78B 参数区扩展帧绝不能被单寄存器读误吃，否则握手后寄存器读取会串包。
        let singleReq = try ModbusCodec.readHolding(address: WDG.waterAlarmRegister, count: 1)
        XCTAssertTrue(ModbusCodec.matchesResponse(fc03Frame(words: [0]), request: singleReq, expectedFC: 0x03))
        XCTAssertFalse(ModbusCodec.matchesResponse(ext39, request: singleReq, expectedFC: 0x03))

        // 遥测 1404 原有 20/22 字双兼容保持不变
        let telReq = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: WDG.telemetryCount)
        XCTAssertTrue(ModbusCodec.matchesResponse(fc03Frame(words: Array(repeating: 0, count: 20)), request: telReq, expectedFC: 0x03))
        XCTAssertTrue(ModbusCodec.matchesResponse(fc03Frame(words: Array(repeating: 0, count: 22)), request: telReq, expectedFC: 0x03))
        XCTAssertFalse(ModbusCodec.matchesResponse(fc03Frame(words: Array(repeating: 0, count: 21)), request: telReq, expectedFC: 0x03))
    }
}
