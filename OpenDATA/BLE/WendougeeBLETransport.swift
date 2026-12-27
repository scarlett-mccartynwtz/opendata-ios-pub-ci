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
    private var pendingCharServices = 0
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
        guard central.state == .poweredOn else { onError?(stateDescription); return }
        // DATA-S / LITA 实测广播只带本地名，按 1910 服务过滤会漏掉机器；全量扫描后在 didDiscover 里严格过滤。
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        onScanningChanged?(true)
    }

    func startExpandedScan() {
        startScan()
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
        onScanningChanged?(false)
    }

    // MARK: - 连接与断开

    func connect(id: UUID) {
        guard central.state == .poweredOn else { onError?(stateDescription); return }
        stopScan()

        if let old = connectedPeripheral, old.identifier != id, old.state != .disconnected {
            central.cancelPeripheralConnection(old)
        }

        var target = peripherals[id]
        if target == nil {
            target = central.retrievePeripherals(withIdentifiers: [id]).first
        }
        if target == nil {
            target = central.retrieveConnectedPeripherals(withServices: [serviceCBUUID]).first(where: { $0.identifier == id })
        }
        guard let p = target else {
            onError?("系统缓存中未找到该设备，请点重新扫描后再连接")
            return
        }
        cleanupSession()
        connectedPeripheral = p
        p.delegate = self
        peripherals[p.identifier] = p
        central.connect(p, options: nil)
        armConnectTimeout(for: p)
    }

    func disconnect() {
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

    private func armConnectTimeout(for p: CBPeripheral) {
        cancelConnectTimeout()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.connectedPeripheral?.identifier == p.identifier, !self.readyNotified else { return }
            self.onError?("连接握手超时：请确认已退出温豆季 E-Bar App（后台也划掉）并靠近机器")
            self.central.cancelPeripheralConnection(p)
        }
        connectTimeoutWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.0, execute: item)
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
        pendingCharServices = 0
        modbusChar = nil
        controlChar = nil
    }

    // MARK: - 写入队列（一帧一写 + 帧间最小间隔 + MTU 未就绪时短时等待而非拆包）

    func writeModbus(_ data: Data) {
        enqueueFrame(data, isModbus: true)
    }

    func writeControl(_ data: Data) {
        guard controlChar != nil else { return }
        enqueueFrame(data, isModbus: false)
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
        onCentralState?(central.state)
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
        connectedPeripheral = peripheral
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
        onConnected?(peripheral.identifier, peripheral.name ?? "WDG_Data")
        // GeeFlow POST_CONNECT_SETTLE_MS：给链路短暂稳定时间再做服务发现
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak peripheral] in
            guard let self, let peripheral, self.connectedPeripheral === peripheral else { return }
            peripheral.discoverServices([self.serviceCBUUID])
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        cancelConnectTimeout()
        cleanupSession()
        if connectedPeripheral === peripheral { connectedPeripheral = nil }
        onDisconnected?(peripheral.identifier, error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        cancelConnectTimeout()
        cleanupSession()
        if connectedPeripheral === peripheral { connectedPeripheral = nil }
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
        pendingCharServices = services.count
        for s in services {
            peripheral.discoverCharacteristics([modbusUUID, controlUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if pendingCharServices > 0 { pendingCharServices -= 1 }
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
        if modbusChar == nil && pendingCharServices == 0 && !subscribing {
            onError?("未找到 Modbus 特征 2B10（请确认连接的是温豆季 DATA / DATA-S 咖啡机）")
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
        if characteristic.uuid == modbusUUID { onModbusData?(data) }
        else if characteristic.uuid == controlUUID { onControlData?(data) }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        drainOutbox()
    }
}
