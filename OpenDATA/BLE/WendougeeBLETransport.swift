import OpenDATACore
import Foundation
import CoreBluetooth

struct DiscoveredMachine: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var lastSeen: Date
    var isLikelyData: Bool
    var modelHint: String = ""

    var shortID: String { String(id.uuidString.prefix(8)) }

    init(id: UUID, name: String, rssi: Int, lastSeen: Date, isLikelyData: Bool, modelHint: String = "") {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.lastSeen = lastSeen
        self.isLikelyData = isLikelyData
        self.modelHint = modelHint.isEmpty ? WendougeeDiscovery.modelLabel(name) : modelHint
    }
}

/// 只负责 CoreBluetooth 字节管道，所有回调都在主队列触发。协议与队列调度在 MachineManager。
/// 实现依据 GeeFlow（iOS/Android 真机）、wendougee-data-ha 与 LitaLite 实测：
/// - 广播包通常只有本地名（WDG_Data_xxx / Wendougee_XXX）+ TX power，不带 1910 服务 UUID，因此必须全量扫描后按名字识别；
/// - 写入统一优先 .withoutResponse；Modbus 帧必须整帧一写，禁止在 MTU 未协商完成时拆成 20 字节碎片；
/// - 订阅前先关闭通知再打开，强制 CCCD 0x0000 -> 0x0001 写入到达设备。
final class WendougeeBLETransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onCentralState: ((CBManagerState) -> Void)?
    var onDiscovered: ((DiscoveredMachine) -> Void)?
    var onConnected: ((UUID, String) -> Void)?
    var onDisconnected: ((UUID, Error?) -> Void)?
    var onReady: ((UUID) -> Void)?
    var onModbusData: ((Data) -> Void)?
    var onControlData: ((Data) -> Void)?
    var onError: ((String) -> Void)?
    var onScanningChanged: ((Bool) -> Void)?
    /// 按 UUID 直连时系统外设缓存未命中（自签覆盖/换证书更新或系统清缓存后常见），通知上层转广播扫描找回。
    var onConnectTargetUnavailable: ((UUID) -> Void)?

    private var pendingScanRequest = false
    private var pendingConnectID: UUID? = nil
    private var powerWaitWork: DispatchWorkItem?
    private var scanIntended = false
    private var scanLivenessWork: DispatchWorkItem?
    private var intendedPeripheralID: UUID? = nil

    private struct OutboundFrame {
        var data: Data
        let isModbus: Bool
        var waitTicks: Int
    }

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var modbusChar: CBCharacteristic?
    private var controlChar: CBCharacteristic?

    private var outbox: [OutboundFrame] = []
    private var waitingWriteResponse = false
    private var writePacing = false

    private var readyNotified = false
    private var subscribing = false
    private var discoveredAllServicesFallback = false
    private var pendingServiceInstances: [CBService] = []
    private var didFallbackAllCharacteristics = false
    private var readyCallbackWorkItem: DispatchWorkItem?

    private var connectTimeoutWork: DispatchWorkItem?
    private var notifyConfirmTimeoutWork: DispatchWorkItem?
    private var writeResponseTimeoutWork: DispatchWorkItem?

    private let serviceCBUUID = CBUUID(string: WDG.serviceUUID)
    private let modbusUUID = CBUUID(string: WDG.modbusCharUUID)
    private let controlUUID = CBUUID(string: WDG.controlCharUUID)

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: DispatchQueue.main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    var isPoweredOn: Bool { central.state == .poweredOn }
    var isScanning: Bool { central.isScanning }
    /// 底层是否仍持有正在连接或握手/会话中的外设（上层自动重连据此避免在握手窗口内误打断链路）。
    var isLinkInProgress: Bool { connectedPeripheral != nil }
    var hasPendingBleWork: Bool { pendingConnectID != nil || pendingScanRequest }
    var hasControlChannel: Bool { controlChar != nil }
    var stateDescription: String {
        switch central.state {
        case .poweredOn: return "蓝牙已开启"
        case .poweredOff: return "请开启手机蓝牙"
        case .unauthorized: return "蓝牙权限未授予（请到系统设置允许 OpenDATA 使用蓝牙）"
        case .unsupported: return "本设备不支持 BLE"
        case .resetting: return "蓝牙重置中"
        default: return "蓝牙初始化中"
        }
    }

    // MARK: - 扫描

    func startScan() {
        let st = central.state.blePolicyState
        if let err = BleConnectionPolicy.immediateError(for: st) {
            pendingScanRequest = false
            stopScanLivenessMonitor()
            onScanningChanged?(false)
            onError?(err)
            return
        }
        if st != .poweredOn {
            // .unknown / .resetting 过渡态：排队等 .poweredOn 后自动执行，不再立即报「蓝牙初始化中」错误黄条。
            pendingScanRequest = true
            pendingConnectID = nil
            armPowerWaitWatchdog()
            onScanningChanged?(true)
            return
        }
        pendingScanRequest = false
        pendingConnectID = nil
        performScan()
    }

    private func performScan() {
        guard central.state == .poweredOn else { return }
        pendingScanRequest = false
        powerWaitWork?.cancel()
        powerWaitWork = nil
        scanIntended = true
        // DATA-S / LITA 实测广播只带本地名，按 1910 服务过滤会漏掉机器；全量扫描后在 didDiscover 里严格过滤。
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        onScanningChanged?(true)
        scheduleScanLivenessCheck()
    }

    private func scheduleScanLivenessCheck() {
        scanLivenessWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.scanIntended else { return }
            guard self.central.state == .poweredOn else {
                self.stopScanLivenessMonitor()
                self.onScanningChanged?(false)
                return
            }
            // iOS 上多个 CBCentralManager 共享扫描调度（如秤/磨豆机后台重连发起连接）时，系统可能静默停掉本 central 的扫描。
            // 只要扫描意图仍在而底层 isScanning 已为 false，立即自动恢复扫描。
            if !self.central.isScanning {
                self.central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            }
            self.onScanningChanged?(self.central.isScanning)
            self.scheduleScanLivenessCheck()
        }
        scanLivenessWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }

    private func stopScanLivenessMonitor() {
        scanIntended = false
        scanLivenessWork?.cancel()
        scanLivenessWork = nil
    }

    private func armPowerWaitWatchdog() {
        powerWaitWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let st = self.central.state.blePolicyState
            guard st != .poweredOn else { return }
            guard self.pendingScanRequest || self.pendingConnectID != nil else { return }
            self.pendingScanRequest = false
            self.pendingConnectID = nil
            self.powerWaitWork = nil
            self.onScanningChanged?(false)
            self.onError?(BleConnectionPolicy.powerWaitTimeoutError(for: st))
        }
        powerWaitWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + BleConnectionPolicy.powerOnDeferTimeoutSeconds, execute: item)
    }

    func startExpandedScan() {
        startScan()
    }

    func stopScan() {
        pendingScanRequest = false
        // stopScan 绝不清 pendingConnectID：连接弹窗关闭触发 onDisappear -> stopScan 时，
        // 已排队等待蓝牙 .poweredOn 的用户连接意图必须继续执行。
        if pendingConnectID == nil {
            powerWaitWork?.cancel()
            powerWaitWork = nil
        }
        stopScanLivenessMonitor()
        if central.isScanning { central.stopScan() }
        onScanningChanged?(false)
    }

    // MARK: - 连接与断开

    func connect(id: UUID) {
        let st = central.state.blePolicyState
        if let err = BleConnectionPolicy.immediateError(for: st) {
            pendingConnectID = nil
            onScanningChanged?(false)
            onError?(err)
            return
        }
        if st != .poweredOn {
            // .unknown / .resetting：排队保留连接目标，等蓝牙 .poweredOn 自动执行
            pendingConnectID = id
            pendingScanRequest = false
            stopScanLivenessMonitor()
            if central.isScanning { central.stopScan() }
            armPowerWaitWatchdog()
            return
        }
        powerWaitWork?.cancel()
        powerWaitWork = nil
        pendingConnectID = nil
        performConnect(id: id)
    }

    private func performConnect(id: UUID) {
        guard central.state == .poweredOn else { return }
        stopScan()

        if let old = connectedPeripheral, old.state != .disconnected {
            central.cancelPeripheralConnection(old)
        }
        // 重发连接前先清空旧外设引用与意图标记，杜绝卡在 connecting 的旧对象让状态判断失真
        connectedPeripheral = nil
        intendedPeripheralID = nil

        var target = peripherals[id]
        if target == nil {
            target = central.retrievePeripherals(withIdentifiers: [id]).first
        }
        if target == nil {
            target = central.retrieveConnectedPeripherals(withServices: [serviceCBUUID]).first(where: { $0.identifier == id })
        }
        guard let p = target else {
            // 自签换证书更新 / 系统清缓存后 lastPeripheralID 可能 retrieve 不到：
            // 交给上层立即转广播扫描按名称/MAC 找回，不再只报「系统缓存中未找到该设备」后干等。
            onConnectTargetUnavailable?(id)
            return
        }
        cleanupSession()
        intendedPeripheralID = id
        connectedPeripheral = p
        p.delegate = self
        peripherals[p.identifier] = p
        central.connect(p, options: nil)
        armConnectTimeout(for: p, seconds: 25.0)
    }

    func disconnect() {
        pendingConnectID = nil
        pendingScanRequest = false
        powerWaitWork?.cancel()
        powerWaitWork = nil
        stopScanLivenessMonitor()
        stopScan()
        cancelConnectTimeout()
        cleanupSession()
        if let p = connectedPeripheral {
            connectedPeripheral = nil
            central.cancelPeripheralConnection(p)
        }
    }

    func forgetPeripherals() {
        disconnect()
        peripherals.removeAll()
    }

    private func armConnectTimeout(for p: CBPeripheral, seconds: TimeInterval) {
        cancelConnectTimeout()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.connectedPeripheral?.identifier == p.identifier, !self.readyNotified else { return }
            self.onError?("连接握手超时，正在自动重试并扫描找回…")
            self.cancelConnectTimeout()
            self.cleanupSession()
            // 先置空目标标识，使随后 cancelPeripheralConnection 引起的迟到 didDisconnect/didFailToConnect
            // 被 isCurrentLinkPeripheral 忽略，绝不会二次回调 onDisconnected。
            self.connectedPeripheral = nil
            self.intendedPeripheralID = nil
            self.central.cancelPeripheralConnection(p)
            // 主动保证恰好一次失败/断开通知：iOS 取消 connecting 状态外设时经常不回调任何 delegate，
            // 若不主动通知，底层连接标志会永久卡死、上层收不到 onDisconnected 而永不自动重连（只能手动点连接）。
            self.onDisconnected?(p.identifier, NSError(domain: "OpenDATABLE", code: -10, userInfo: [NSLocalizedDescriptionKey: "连接握手超时"]))
        }
        connectTimeoutWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func cancelConnectTimeout() {
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
    }

    private func cleanupSession() {
        readyCallbackWorkItem?.cancel()
        readyCallbackWorkItem = nil
        notifyConfirmTimeoutWork?.cancel()
        notifyConfirmTimeoutWork = nil
        writeResponseTimeoutWork?.cancel()
        writeResponseTimeoutWork = nil
        cancelConnectTimeout()
        outbox.removeAll()
        waitingWriteResponse = false
        writePacing = false
        readyNotified = false
        subscribing = false
        discoveredAllServicesFallback = false
        pendingServiceInstances.removeAll()
        didFallbackAllCharacteristics = false
        modbusChar = nil
        controlChar = nil
    }

    // MARK: - 写入队列（一帧一写 + 帧间最小间隔 + MTU 未就绪时短时等待而非拆包）

    func writeModbus(_ data: Data) {
        enqueueFrame(data, isModbus: true)
    }

    @discardableResult
    func writeControl(_ data: Data) -> Bool {
        guard controlChar != nil, connectedPeripheral != nil else { return false }
        enqueueFrame(data, isModbus: false)
        return true
    }

    private func enqueueFrame(_ data: Data, isModbus: Bool) {
        guard connectedPeripheral != nil, !data.isEmpty else { return }
        // 队列积压保护：防止 UI 连点导致控制帧无限滞后
        if !isModbus, outbox.count >= 24 {
            if let firstCtrl = outbox.firstIndex(where: { !$0.isModbus }) {
                outbox.remove(at: firstCtrl)
            }
        }
        outbox.append(OutboundFrame(data: data, isModbus: isModbus, waitTicks: 0))
        drainOutbox()
    }

    private func drainOutbox() {
        guard !waitingWriteResponse, !writePacing else { return }
        guard let p = connectedPeripheral, p.state == .connected else { return }
        guard !outbox.isEmpty else { return }

        let item = outbox[0]
        guard let char = item.isModbus ? modbusChar : controlChar else {
            outbox.removeFirst()
            drainOutbox()
            return
        }
        let type: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let maxLen = max(20, p.maximumWriteValueLength(for: type))

        if item.data.count > maxLen {
            // MTU 交换通常在连接后几百毫秒内完成；宁可等最多 800ms 整帧发送，也绝不把 Modbus 帧切碎导致固件 CRC 丢包。
            if item.waitTicks < 20 {
                outbox[0].waitTicks += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    self?.drainOutbox()
                }
                return
            }
            // 极端小 MTU 兜底（正常 DATA-S 不会走到这里）：分包发送
            let chunk = item.data.subdata(in: 0..<maxLen)
            let rest = item.data.subdata(in: maxLen..<item.data.count)
            outbox.removeFirst()
            outbox.insert(OutboundFrame(data: rest, isModbus: item.isModbus, waitTicks: 0), at: 0)
            writeRaw(chunk, to: char, type: type, peripheral: p)
            return
        }

        if type == .withoutResponse && !p.canSendWriteWithoutResponse {
            return // 等 peripheralIsReady 回调
        }
        outbox.removeFirst()
        writeRaw(item.data, to: char, type: type, peripheral: p)
    }

    private func writeRaw(_ data: Data, to char: CBCharacteristic, type: CBCharacteristicWriteType, peripheral p: CBPeripheral) {
        p.writeValue(data, for: char, type: type)
        if type == .withResponse {
            waitingWriteResponse = true
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.waitingWriteResponse else { return }
                self.waitingWriteResponse = false
                self.drainOutbox()
            }
            writeResponseTimeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
        } else {
            writePacing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.022) { [weak self] in
                guard let self else { return }
                self.writePacing = false
                self.drainOutbox()
            }
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        onCentralState?(state)
        switch state {
        case .poweredOn:
            powerWaitWork?.cancel()
            powerWaitWork = nil
            if let pid = pendingConnectID {
                // 蓝牙就绪后优先补执行排队的连接请求
                pendingConnectID = nil
                pendingScanRequest = false
                performConnect(id: pid)
            } else if pendingScanRequest {
                pendingScanRequest = false
                performScan()
            }
        case .poweredOff, .unauthorized, .unsupported:
            pendingScanRequest = false
            pendingConnectID = nil
            powerWaitWork?.cancel()
            powerWaitWork = nil
            stopScanLivenessMonitor()
            onScanningChanged?(false)
        case .unknown, .resetting:
            // 蓝牙服务挂载/重置期间保留排队意图；若没在排队，同步真实扫描停止状态
            if pendingScanRequest || pendingConnectID != nil {
                onScanningChanged?(pendingScanRequest && pendingConnectID == nil)
            } else {
                stopScanLivenessMonitor()
                onScanningChanged?(false)
            }
        @unknown default:
            stopScanLivenessMonitor()
            onScanningChanged?(false)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (localName?.isEmpty == false ? localName! : (peripheral.name ?? ""))
        let advUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let overflowUUIDs = (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID]) ?? []
        let serviceStrings = (advUUIDs + overflowUUIDs).map { $0.uuidString }

        guard WendougeeDiscovery.isCandidate(name: name.isEmpty ? nil : name, advertisedServices: serviceStrings) else { return }
        let cleanName = name.isEmpty ? "WDG_Data" : name
        peripherals[peripheral.identifier] = peripheral
        onDiscovered?(DiscoveredMachine(id: peripheral.identifier, name: cleanName, rssi: RSSI.intValue,
                                        lastSeen: Date(), isLikelyData: true,
                                        modelHint: WendougeeDiscovery.modelLabel(cleanName)))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if let intended = intendedPeripheralID, intended != peripheral.identifier {
            // 用户已改连另一台机器或取消了本次连接，迟到的旧外设连接回调不得抢占会话
            central.cancelPeripheralConnection(peripheral)
            return
        }
        intendedPeripheralID = peripheral.identifier
        connectedPeripheral = peripheral
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
        onConnected?(peripheral.identifier, peripheral.name ?? "WDG_Data")
        // GATT 已连上后给服务发现 + 订阅握手一份全新的完整时间窗，避免弱信号下被 15s 一刀切拆掉
        armConnectTimeout(for: peripheral, seconds: 20.0)
        // GeeFlow POST_CONNECT_SETTLE_MS：给链路短暂稳定时间再做服务发现
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak peripheral] in
            guard let self, let peripheral, self.connectedPeripheral === peripheral else { return }
            peripheral.discoverServices([self.serviceCBUUID])
        }
    }

    private func isCurrentLinkPeripheral(_ peripheral: CBPeripheral) -> Bool {
        if let cur = connectedPeripheral { return cur.identifier == peripheral.identifier }
        return intendedPeripheralID == peripheral.identifier
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard isCurrentLinkPeripheral(peripheral) else { return }
        cancelConnectTimeout()
        cleanupSession()
        if connectedPeripheral === peripheral { connectedPeripheral = nil }
        intendedPeripheralID = nil
        onDisconnected?(peripheral.identifier, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        // 切换机器/重连时旧外设的迟到断开回调绝不能清理新连接会话或触发旧 UUID 的自动重连
        guard isCurrentLinkPeripheral(peripheral) else { return }
        cancelConnectTimeout()
        cleanupSession()
        if connectedPeripheral === peripheral { connectedPeripheral = nil }
        intendedPeripheralID = nil
        onDisconnected?(peripheral.identifier, error)
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            if !discoveredAllServicesFallback {
                discoveredAllServicesFallback = true
                peripheral.discoverServices(nil)
            } else {
                onError?("服务发现失败：\(error.localizedDescription)")
                central.cancelPeripheralConnection(peripheral)
            }
            return
        }
        let services = peripheral.services ?? []
        if services.isEmpty {
            if !discoveredAllServicesFallback {
                discoveredAllServicesFallback = true
                peripheral.discoverServices(nil)
            } else {
                onError?("未发现咖啡机 GATT 服务，请确认未连接错设备")
                central.cancelPeripheralConnection(peripheral)
            }
            return
        }
        if !services.contains(where: { $0.uuid == serviceCBUUID }) && !discoveredAllServicesFallback {
            discoveredAllServicesFallback = true
            peripheral.discoverServices(nil)
            return
        }
        let targetServices: [CBService]
        if let s1910 = services.first(where: { $0.uuid == serviceCBUUID }) {
            targetServices = [s1910]
        } else {
            targetServices = services
        }
        pendingServiceInstances = targetServices
        didFallbackAllCharacteristics = false
        for s in targetServices {
            peripheral.discoverCharacteristics([modbusUUID, controlUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // 按服务实例精确移除，杜绝多服务/重复服务下计数错位提前归零误断开
        pendingServiceInstances.removeAll { $0 === service }
        if error == nil {
            for c in service.characteristics ?? [] {
                if c.uuid == modbusUUID { modbusChar = c }
                if c.uuid == controlUUID { controlChar = c }
            }
        }
        if let mc = modbusChar, !subscribing {
            beginSubscriptions(on: peripheral, modbus: mc)
            return
        }
        if modbusChar == nil && pendingServiceInstances.isEmpty && !subscribing {
            // 指定 UUID 过滤发现可能在 iOS 特征缓存下漏返回：兜底做一次全量特征发现再判定
            if !didFallbackAllCharacteristics {
                didFallbackAllCharacteristics = true
                let all = peripheral.services ?? [service]
                pendingServiceInstances = all
                for s in all {
                    peripheral.discoverCharacteristics(nil, for: s)
                }
                return
            }
            onError?("未找到 Modbus 特征 2B10（请确认连接的是温豆季 DATA-S / LITA 咖啡机）")
            central.cancelPeripheralConnection(peripheral)
        }
    }

    private func beginSubscriptions(on peripheral: CBPeripheral, modbus mc: CBCharacteristic) {
        subscribing = true
        // 先关闭两个特征的通知，确保 CCCD 经历 0x0000 -> 0x0001（GeeFlow 实测关键步骤）
        peripheral.setNotifyValue(false, for: mc)
        if let cc = controlChar, cc.properties.contains(.notify) {
            peripheral.setNotifyValue(false, for: cc)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self, weak peripheral] in
            guard let self, let peripheral, self.connectedPeripheral === peripheral, self.modbusChar != nil else { return }
            peripheral.setNotifyValue(true, for: mc)
            if let cc = self.controlChar, cc.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: cc)
            }
            // 若 1.5s 内系统未回调 didUpdateNotificationStateFor，保底放行（防某些固件 CCCD 回调丢失导致永远卡在连接中）
            let work = DispatchWorkItem { [weak self, weak peripheral] in
                guard let self, let peripheral else { return }
                self.finishReadyIfNeeded(on: peripheral, force: true)
            }
            self.notifyConfirmTimeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }

    private func finishReadyIfNeeded(on peripheral: CBPeripheral, force: Bool) {
        guard !readyNotified, connectedPeripheral === peripheral, modbusChar != nil else { return }
        if !force {
            guard let mc = modbusChar, mc.isNotifying else { return }
        }
        notifyConfirmTimeoutWork?.cancel()
        notifyConfirmTimeoutWork = nil
        readyCallbackWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral, self.connectedPeripheral === peripheral, !self.readyNotified else { return }
            self.readyNotified = true
            self.cancelConnectTimeout()
            // GeeFlow CCCD_SETTLE_DELAY_MS = 200ms：确保 CCCD 与初始语言帧不挤在同一毫秒
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.connectedPeripheral === peripheral, self.modbusChar != nil else { return }
                self.onReady?(peripheral.identifier)
            }
        }
        readyCallbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == controlUUID {
            // 2C10 是配件桥接/心跳通道，订阅异常不影响主 Modbus 控制链路
            return
        }
        if let error {
            onError?("数据通知订阅失败：\(error.localizedDescription)")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        if characteristic.uuid == modbusUUID {
            finishReadyIfNeeded(on: peripheral, force: false)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == modbusUUID || characteristic.uuid == controlUUID else { return }
        if error != nil && !readyNotified {
            // 初始化阶段带响应写失败给一次提示，由上层超时重试兜底
            onError?("蓝牙写入失败：\(error?.localizedDescription ?? "")")
        }
        writeResponseTimeoutWork?.cancel()
        writeResponseTimeoutWork = nil
        waitingWriteResponse = false
        writePacing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            self.writePacing = false
            self.drainOutbox()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { return }
        let data = characteristic.value ?? Data()
        if characteristic.uuid == modbusUUID || (modbusChar != nil && characteristic === modbusChar) {
            onModbusData?(data)
        } else if characteristic.uuid == controlUUID || (controlChar != nil && characteristic === controlChar) {
            onControlData?(data)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        drainOutbox()
    }
}

private extension CBManagerState {
    var blePolicyState: BlePowerState {
        switch self {
        case .unknown: return .unknown
        case .resetting: return .resetting
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorized
        case .unsupported: return .unsupported
        case .poweredOn: return .poweredOn
        @unknown default: return .unknown
        }
    }
}
