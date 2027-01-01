import OpenDATACore
import Foundation
import CoreBluetooth

struct DirectScaleCandidate: Identifiable, Equatable {
    let id: UUID
    var name: String
    var kind: DirectScaleKind
    var rssi: Int
}

private final class ScaleBLETransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onState: ((Bool) -> Void)?
    var onDiscover: ((DirectScaleCandidate) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: ((String?) -> Void)?
    var onReady: ((DirectScaleKind) -> Void)?
    var onValue: ((Data) -> Void)?
    var onError: ((String) -> Void)?

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var pendingWrites: [Data] = []
    private var writeInFlight = false
    private var kind: DirectScaleKind = .bookoo
    private var expectedCharServiceIDs: Set<String> = []
    private var seenCharServiceIDs: Set<String> = []
    private var discoveryCompleted = false
    private var discoveryFallbackTask: Task<Void, Never>?
    private var pendingReconnectCandidate: DirectScaleCandidate?
    private var reconnectKickoffWork: DispatchWorkItem?
    private var notifyEnabled = false
    private var readyEmitted = false
    private var manualDisconnect = false
    private var connectInProgress = false
    private var diagnosticUUIDs: [String] = []
    private var autoConnectSearchTarget: DirectScaleCandidate?
    private var autoConnectSearchTimeoutTask: Task<Void, Never>?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: DispatchQueue.main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    var isScanning: Bool { central.isScanning }
    var isAutoSearching: Bool { autoConnectSearchTarget != nil }

    func cancelAutoSearchOnly() {
        autoConnectSearchTarget = nil
        autoConnectSearchTimeoutTask?.cancel()
        autoConnectSearchTimeoutTask = nil
        stopScan()
    }

    func scan() {
        guard central.state == .poweredOn else { onError?("请先开启手机蓝牙并授权蓝牙权限"); return }
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
    }

    private func resetSessionState() {
        writeChar = nil
        notifyChar = nil
        pendingWrites.removeAll()
        writeInFlight = false
        expectedCharServiceIDs.removeAll()
        seenCharServiceIDs.removeAll()
        discoveryCompleted = false
        discoveryFallbackTask?.cancel()
        discoveryFallbackTask = nil
        notifyEnabled = false
        readyEmitted = false
        connectInProgress = false
        diagnosticUUIDs.removeAll(keepingCapacity: true)
    }

    func connect(candidate: DirectScaleCandidate) {
        guard central.state == .poweredOn else { onError?("蓝牙未开启或权限受限"); return }
        guard let p = peripherals[candidate.id] ?? central.retrievePeripherals(withIdentifiers: [candidate.id]).first else {
            // retrievePeripherals 找不到（App 冷启动系统未缓存 / Acaia 未缓存服务）：自动开启定向扫描按 UUID 找回并连接，不再直接报错放弃
            beginTargetedSearchForConnect(candidate)
            return
        }
        // 同一台秤处于已连接/连接中时，不能边 cancelPeripheralConnection 边立刻 connect（Acaia 单连接模块会拒绝或刚连上即被拆断）。
        // 先等系统完成断开（didDisconnectPeripheral）后再全新发起连接；1.5s 未收到断开回调则兜底发起。
        if let cur = active, cur.identifier == candidate.id, cur.state == .connected || cur.state == .connecting {
            pendingReconnectCandidate = candidate
            reconnectKickoffWork?.cancel()
            manualDisconnect = false
            stopScan()
            resetSessionState()
            active = cur
            cur.delegate = self
            central.cancelPeripheralConnection(cur)
            let work = DispatchWorkItem { [weak self, weak cur] in
                guard let self, let cur, self.pendingReconnectCandidate?.id == candidate.id else { return }
                self.reconnectKickoffWork = nil
                self.pendingReconnectCandidate = nil
                self.startFreshConnect(candidate, peripheral: cur)
            }
            reconnectKickoffWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            return
        }
        startFreshConnect(candidate, peripheral: p)
    }

    private func beginTargetedSearchForConnect(_ candidate: DirectScaleCandidate) {
        autoConnectSearchTarget = candidate
        autoConnectSearchTimeoutTask?.cancel()
        central.stopScan()
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        onError?("正在自动搜索 \(candidate.name) 并等待连接…")
        autoConnectSearchTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.autoConnectSearchTarget?.id == candidate.id else { return }
            self.autoConnectSearchTarget = nil
            self.autoConnectSearchTimeoutTask = nil
            self.stopScan()
            // 触发外层 onDisconnected 以推进下一轮退避重连
            if let active = self.active, active.identifier == candidate.id {
                return
            }
            self.onDisconnected?("暂未搜到目标电子秤广播")
        }
    }

    private func startFreshConnect(_ candidate: DirectScaleCandidate, peripheral p: CBPeripheral) {
        autoConnectSearchTarget = nil
        autoConnectSearchTimeoutTask?.cancel()
        autoConnectSearchTimeoutTask = nil
        reconnectKickoffWork?.cancel()
        reconnectKickoffWork = nil
        pendingReconnectCandidate = nil
        manualDisconnect = false
        stopScan()
        if let old = active, old.identifier != p.identifier {
            old.delegate = nil
            central.cancelPeripheralConnection(old)
        }
        resetSessionState()
        kind = candidate.kind
        connectInProgress = true
        active = p
        p.delegate = self
        central.connect(p, options: nil)
    }

    func disconnect() {
        manualDisconnect = true
        autoConnectSearchTarget = nil
        autoConnectSearchTimeoutTask?.cancel()
        autoConnectSearchTimeoutTask = nil
        pendingReconnectCandidate = nil
        reconnectKickoffWork?.cancel()
        reconnectKickoffWork = nil
        stopScan()
        if let p = active {
            p.delegate = nil
            central.cancelPeripheralConnection(p)
        }
        active = nil
        resetSessionState()
        onDisconnected?(nil)
    }

    private func failSession(_ reason: String) {
        guard connectInProgress || active != nil else { return }
        manualDisconnect = true
        pendingReconnectCandidate = nil
        reconnectKickoffWork?.cancel()
        reconnectKickoffWork = nil
        if let p = active {
            p.delegate = nil
            central.cancelPeripheralConnection(p)
        }
        active = nil
        resetSessionState()
        onDisconnected?(reason)
    }

    func write(_ data: Data) {
        guard connectInProgress || readyEmitted, active != nil, writeChar != nil else { return }
        if pendingWrites.count < 48 {
            pendingWrites.append(data)
        }
        drain()
    }

    private func drain() {
        guard let p = active, let c = writeChar, !pendingWrites.isEmpty else { return }
        if kind == .acaia {
            // Acaia Open Protocol 2.2 要求优先 Write Without Response；canSendWriteWithoutResponse 为 false 时排队等待。
            if c.properties.contains(.writeWithoutResponse) {
                while !pendingWrites.isEmpty && p.canSendWriteWithoutResponse {
                    let next = pendingWrites.removeFirst()
                    p.writeValue(next, for: c, type: .withoutResponse)
                }
            } else if c.properties.contains(.write) {
                guard !writeInFlight else { return }
                let next = pendingWrites.removeFirst()
                writeInFlight = true
                p.writeValue(next, for: c, type: .withResponse)
            }
            return
        }
        // 与 OpenHOYI DeviceSession 一致：优先 withResponse（特征声明支持 .write 时），否则 withoutResponse
        if c.properties.contains(.write) {
            guard !writeInFlight else { return }
            let next = pendingWrites.removeFirst()
            writeInFlight = true
            p.writeValue(next, for: c, type: .withResponse)
        } else {
            while !pendingWrites.isEmpty && p.canSendWriteWithoutResponse {
                let next = pendingWrites.removeFirst()
                p.writeValue(next, for: c, type: .withoutResponse)
            }
        }
    }

    private func targetNotifyCBUUID() -> CBUUID {
        CBUUID(string: kind == .bookoo ? BookooCodec.notifyUUID : TimemoreCodec.notifyUUID)
    }

    private func targetWriteCBUUID() -> CBUUID {
        CBUUID(string: kind == .bookoo ? BookooCodec.writeUUID : TimemoreCodec.writeUUID)
    }

    private func matchesUUID(_ u: CBUUID, expectedUUIDString: String, expectedCB: CBUUID) -> Bool {
        u.isEqual(expectedCB) || canonicalBLEUUID(u.uuidString) == expectedUUIDString.lowercased()
    }

    private func shortID(_ u: CBUUID) -> String {
        let full = canonicalBLEUUID(u.uuidString)
        if full.hasSuffix("-0000-1000-8000-00805f9b34fb"), full.hasPrefix("0000") {
            return String(full.prefix(8)).suffix(4).uppercased()
        }
        return String(u.uuidString.prefix(8))
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onState?(central.state == .poweredOn)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (localName?.isEmpty == false ? localName! : (peripheral.name ?? ""))
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString } ?? []
        let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        // 先缓存 peripheral 对象：即使广播名被用户自定义导致 classify 不识别，定向 UUID 重连仍能找到并连上
        peripherals[peripheral.identifier] = peripheral
        if let target = autoConnectSearchTarget, peripheral.identifier == target.id {
            autoConnectSearchTarget = nil
            autoConnectSearchTimeoutTask?.cancel()
            autoConnectSearchTimeoutTask = nil
            stopScan()
            let liveName = (name.isEmpty ? target.name : name)
            let updated = DirectScaleCandidate(id: target.id, name: liveName, kind: target.kind, rssi: RSSI.intValue)
            startFreshConnect(updated, peripheral: peripheral)
            return
        }
        guard let k = DirectScaleClassifier.classify(name: name, serviceUUIDs: uuids, manufacturerData: mfg) else { return }
        let displayName = name.isEmpty ? k.title : name
        onDiscover?(DirectScaleCandidate(id: peripheral.identifier, name: displayName, kind: k, rssi: RSSI.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard active?.identifier == peripheral.identifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.delegate = self
        onConnected?()
        // 发现全部 GATT 服务与特征：BOOKOO_SC 等固件可能把 FF11/FF12 挂在非 0x0FFE 的服务 UUID 下
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard active?.identifier == peripheral.identifier || manualDisconnect else { return }
        active = nil
        resetSessionState()
        onDisconnected?(error?.localizedDescription ?? "系统无法建立 BLE 连接")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if let pending = pendingReconnectCandidate, pending.id == peripheral.identifier {
            // 同设备重连的内部主动断开：不对外上报断连（避免重置外层连接超时 attempt 计数），直接发起全新连接
            reconnectKickoffWork?.cancel()
            reconnectKickoffWork = nil
            pendingReconnectCandidate = nil
            guard !manualDisconnect else { return }
            startFreshConnect(pending, peripheral: peripheral)
            return
        }
        guard active?.identifier == peripheral.identifier else { return }
        let wasManual = manualDisconnect
        active = nil
        resetSessionState()
        if wasManual {
            onDisconnected?(nil)
        } else {
            let msg = error?.localizedDescription ?? "连接意外断开（秤可能已被其他手机或官方 App 占用）"
            onDisconnected?(msg)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == active else { return }
        if let error { failSession("发现 GATT 服务失败：\(error.localizedDescription)"); return }
        let services = peripheral.services ?? []
        guard !services.isEmpty else { failSession("未发现电子秤 GATT 服务，请重连"); return }
        expectedCharServiceIDs = Set(services.map { $0.uuid.uuidString })
        seenCharServiceIDs.removeAll()
        discoveryCompleted = false
        for s in services {
            peripheral.discoverCharacteristics(nil, for: s)
        }
        // 6 秒兜底：个别无关私有服务迟迟不回调时，用已发现的服务继续完成连接判定，避免整轮拖到 18s 超时
        discoveryFallbackTask?.cancel()
        discoveryFallbackTask = Task { @MainActor [weak self, weak peripheral] in
            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
            guard let self, let peripheral, peripheral == self.active, !self.discoveryCompleted else { return }
            self.finishDiscovery(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral == active, !discoveryCompleted else { return }
        seenCharServiceIDs.insert(service.uuid.uuidString)
        for c in service.characteristics ?? [] {
            var tags: [String] = []
            if c.properties.contains(.notify) { tags.append("N") }
            if c.properties.contains(.indicate) { tags.append("I") }
            if c.properties.contains(.write) { tags.append("W") }
            if c.properties.contains(.writeWithoutResponse) { tags.append("WR") }
            let entry = "\(shortID(c.uuid))(\(tags.joined(separator: ",")))"
            if !diagnosticUUIDs.contains(entry) { diagnosticUUIDs.append(entry) }
        }
        if kind == .acaia {
            // Acaia 目标服务一旦自身 notify/write 特征发现完毕即可立即订阅，不必干等无关服务枚举完
            let svcList = peripheral.services ?? []
            for spec in AcaiaScaleCodec.services {
                guard let svc = svcList.first(where: { canonicalBLEUUID($0.uuid.uuidString).lowercased() == spec.serviceUUID }),
                      seenCharServiceIDs.contains(svc.uuid.uuidString) else { continue }
                let chs = svc.characteristics ?? []
                let hasN = chs.contains { matchesUUID($0.uuid, expectedUUIDString: spec.notifyUUID, expectedCB: CBUUID(string: spec.notifyUUID)) }
                let hasW = chs.contains { matchesUUID($0.uuid, expectedUUIDString: spec.writeUUID, expectedCB: CBUUID(string: spec.writeUUID)) }
                if hasN && hasW {
                    finishAcaiaDiscovery(peripheral)
                    return
                }
            }
        }
        if !expectedCharServiceIDs.isEmpty && expectedCharServiceIDs.isSubset(of: seenCharServiceIDs) {
            finishDiscovery(peripheral)
        }
    }

    private func finishDiscovery(_ peripheral: CBPeripheral) {
        guard peripheral == active, !discoveryCompleted else { return }
        if kind == .acaia {
            finishAcaiaDiscovery(peripheral)
            return
        }
        discoveryCompleted = true
        discoveryFallbackTask?.cancel()
        discoveryFallbackTask = nil
        let nCB = targetNotifyCBUUID()
        let wCB = targetWriteCBUUID()
        let nStr = kind == .bookoo ? BookooCodec.notifyUUID : TimemoreCodec.notifyUUID
        let wStr = kind == .bookoo ? BookooCodec.writeUUID : TimemoreCodec.writeUUID
        var foundW: CBCharacteristic?
        var foundN: CBCharacteristic?
        for s in peripheral.services ?? [] {
            for c in s.characteristics ?? [] {
                if matchesUUID(c.uuid, expectedUUIDString: wStr, expectedCB: wCB) { foundW = c }
                if matchesUUID(c.uuid, expectedUUIDString: nStr, expectedCB: nCB) { foundN = c }
            }
        }
        guard let wc = foundW, let nc = foundN else {
            let hint = kind == .bookoo ? "BOOKOO 需 FF11/FF12" : "需 FFF1/FFF2"
            let seen = diagnosticUUIDs.prefix(14).joined(separator: " ")
            failSession("未找到 \(hint)（已发现：\(seen)）")
            return
        }
        guard wc.properties.contains(.write) || wc.properties.contains(.writeWithoutResponse) else {
            failSession("写入特征 \(shortID(wc.uuid)) 不支持写操作")
            return
        }
        writeChar = wc
        notifyChar = nc
        // 部分特征只支持 indicate
        peripheral.setNotifyValue(true, for: nc)
        // 兜底：3.5 秒内若 didUpdateNotificationStateFor 未回调但已处于订阅态，自动完成 ready
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard let self else { return }
            if self.notifyChar === nc && nc.isNotifying && !self.readyEmitted {
                self.notifyEnabled = true
                self.completeReady()
            }
        }
    }

    private func completeReady() {
        guard !readyEmitted, writeChar != nil, notifyEnabled else { return }
        readyEmitted = true
        connectInProgress = false
        onReady?(kind)
    }

    private func finishAcaiaDiscovery(_ peripheral: CBPeripheral) {
        guard !discoveryCompleted else { return }
        discoveryCompleted = true
        discoveryFallbackTask?.cancel()
        discoveryFallbackTask = nil

        let allServices = peripheral.services ?? []
        // 按官方优先级（1820 -> ISSC -> FE40）遍历设备实际提供的服务，选第一组同时找齐 notify + write 特征的服务；
        // 若高优先级服务组特征缓存不全，自动回退尝试其余服务组，不再直接判失败断开。
        var lastDetail = ""
        for spec in AcaiaScaleCodec.services {
            let candidates = allServices.filter { canonicalBLEUUID($0.uuid.uuidString).lowercased() == spec.serviceUUID }
            for service in candidates {
                let chars = service.characteristics ?? []
                let nCB = CBUUID(string: spec.notifyUUID)
                let wCB = CBUUID(string: spec.writeUUID)
                var foundW: CBCharacteristic?
                var foundN: CBCharacteristic?
                for c in chars {
                    if matchesUUID(c.uuid, expectedUUIDString: spec.writeUUID, expectedCB: wCB) { foundW = c }
                    if matchesUUID(c.uuid, expectedUUIDString: spec.notifyUUID, expectedCB: nCB) { foundN = c }
                }
                guard let wc = foundW, let nc = foundN else {
                    lastDetail = "服务 \(shortID(service.uuid)) 下特征不全"
                    continue
                }
                guard wc.properties.contains(.write) || wc.properties.contains(.writeWithoutResponse) else {
                    lastDetail = "服务 \(shortID(service.uuid)) 写入特征不支持写操作"
                    continue
                }
                writeChar = wc
                notifyChar = nc
                peripheral.setNotifyValue(true, for: nc)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 3_500_000_000)
                    guard let self else { return }
                    if self.notifyChar === nc && nc.isNotifying && !self.readyEmitted {
                        self.notifyEnabled = true
                        self.completeReady()
                    }
                }
                return
            }
        }
        let seen = diagnosticUUIDs.prefix(16).joined(separator: " ")
        failSession("未发现完整 Acaia GATT 服务（支持 1820 / 49535343 / FE40；\(lastDetail.isEmpty ? "未匹配到服务组" : lastDetail)）。已发现：\(seen)")
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == active, let nc = notifyChar, characteristic.isEqual(nc) else { return }
        if let error {
            failSession("订阅失败：\(error.localizedDescription)（若系统弹出蓝牙配对请求请点允许；若秤被官方 App 占用请先断开官方 App）")
            return
        }
        notifyEnabled = characteristic.isNotifying
        if notifyEnabled {
            completeReady()
        } else if readyEmitted {
            failSession("电子秤通知已关闭，连接已失效")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == active, error == nil else { return }
        guard let nc = notifyChar, characteristic.uuid.isEqual(nc.uuid) else { return }
        if let data = characteristic.value, !data.isEmpty {
            onValue?(data)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == active else { return }
        writeInFlight = false
        if let error {
            onError?("写入失败：\(error.localizedDescription)")
        }
        drain()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        drain()
    }
}

@MainActor
final class DirectScaleManager: ObservableObject {
    @Published var candidates: [DirectScaleCandidate] = []
    @Published var isScanning = false
    @Published var isConnected = false
    @Published var connectedName = ""
    @Published var kind: DirectScaleKind = .timemoreESP
    @Published var weightG: Double = 0
    @Published private(set) var softwareTareOffsetG: Double = 0
    @Published private(set) var isSoftwareTareActive: Bool = false
    private var lastRawWeightG: Double = 0
    @Published var flowMlS: Double = 0
    @Published var batteryPercent: Int?
    @Published var lastSampleAt: Date?
    @Published var statusText = "未连接直连电子秤"
    @Published var lastTareVerified = false
    @Published var isDemoScale = false
    @Published var connectingCandidateID: UUID?

    private let transport = ScaleBLETransport()
    private var timemoreStream = TimemoreStream()
    private var acaiaSession: AcaiaSessionCore?
    private var acaiaSessionTask: Task<Void, Never>?
    private var acaiaFlow = AcaiaFlowEstimator()
    private var pendingAdvertisedName = ""
    private var acaiaLivenessNotice: String?
    private var acaiaHandshakeAnnounced = false
    private var acaiaHintTasks: [Task<Void, Never>] = []
    private var lastTareAckSuccess = false
    private var tareCounter = 0
    private var demoCupWeightG = 0.0
    private var demoKind: DirectScaleKind = .bookoo
    private var scanTimeoutTask: Task<Void, Never>?
    private var connectAttempt = 0
    var machineWeightProvider: (() -> (weight: Double, flow: Double))? = nil

    // ==================== 直连秤自动重连（秤关机再开机自动连回） ====================
    var autoReconnectEnabled: Bool = true
    private(set) var rememberedCandidate: DirectScaleCandidate?
    private var userManualDisconnect = false
    private var nextReconnectAt: Date = .distantFuture
    private var reconnectFailureCount = 0
    private var reconnectSupervisorTask: Task<Void, Never>?
    private var connectingIsAuto = false
    private var machineBLEPauseUntil: Date = .distantFuture
    var onDirectScaleRemembered: ((DirectScaleCandidate) -> Void)? = nil
    var shouldYieldToBridgeScale: (@MainActor () -> Bool)? = nil

    init() {
        transport.onDiscover = { [weak self] c in
            Task { @MainActor in
                guard let self else { return }
                // 双保险：任何磨豆机名（含 BOOKOO MT80）绝不进入电子秤候选
                if Moto80Protocol.isMotto80Name(c.name) || c.name.lowercased().contains("motto80") { return }
                if let i = self.candidates.firstIndex(where: { $0.id == c.id }) { self.candidates[i] = c }
                else { self.candidates.insert(c, at: 0) }
            }
        }
        transport.onState = { [weak self] ok in
            Task { @MainActor in self?.isScanning = ok && (self?.transport.isScanning ?? false) }
        }
        transport.onConnected = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isScanning = false
                self.statusText = "GATT 已连接，正在发现特征并订阅（若弹出系统配对框请点允许）…"
            }
        }
        transport.onDisconnected = { [weak self] err in
            Task { @MainActor in
                guard let self else { return }
                self.connectAttempt += 1
                self.connectingIsAuto = false
                self.isConnected = false
                self.isDemoScale = false
                self.isScanning = false
                self.connectingCandidateID = nil
                self.connectedName = ""
                self.lastSampleAt = nil
                if let notice = self.acaiaLivenessNotice {
                    self.acaiaLivenessNotice = nil
                    self.statusText = notice
                } else if let err {
                    self.statusText = "连接失败：\(err)"
                } else {
                    self.statusText = "未连接直连电子秤"
                }
                self.scheduleReconnectAfterDrop()
            }
        }
        transport.onReady = { [weak self] k in
            Task { @MainActor in self?.connectingIsAuto = false; self?.didBecomeReady(kind: k) }
        }
        transport.onValue = { [weak self] data in
            Task { @MainActor in self?.handleValue(data) }
        }
        transport.onError = { [weak self] msg in
            Task { @MainActor in self?.statusText = msg }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                self?.stepDemoScale()
            }
        }
        startReconnectSupervisor()
    }

    func restoreRememberedCandidate(id: UUID, name: String, kind: DirectScaleKind) {
        rememberedCandidate = DirectScaleCandidate(id: id, name: name, kind: kind, rssi: -70)
        userManualDisconnect = false
        reconnectFailureCount = 0
        nextReconnectAt = Date().addingTimeInterval(2.0)
    }

    private func scheduleReconnectAfterDrop() {
        guard !userManualDisconnect, autoReconnectEnabled, !isDemoScale, let target = rememberedCandidate else { return }
        if Date() < machineBLEPauseUntil {
            nextReconnectAt = max(nextReconnectAt, machineBLEPauseUntil)
            statusText = "咖啡机连接/扫描优先，电子秤稍后自动重连 \(target.name)"
            return
        }
        reconnectFailureCount = min(8, reconnectFailureCount + 1)
        let backoff: Double
        switch reconnectFailureCount {
        case 1: backoff = 2.0
        case 2: backoff = 4.0
        case 3: backoff = 6.0
        default: backoff = 10.0
        }
        nextReconnectAt = Date().addingTimeInterval(backoff)
        statusText = "秤已断开，\(Int(backoff)) 秒后自动重连 \(target.name)…"
    }

    private func startReconnectSupervisor() {
        if reconnectSupervisorTask != nil { return }
        reconnectSupervisorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.autoReconnectEnabled, !self.userManualDisconnect, !self.isConnected, !self.isDemoScale,
                      let target = self.rememberedCandidate else { continue }
                let now = Date()
                guard now >= self.nextReconnectAt, now >= self.machineBLEPauseUntil else { continue }
                if self.shouldYieldToBridgeScale?() == true {
                    self.nextReconnectAt = now.addingTimeInterval(6.0)
                    continue
                }
                // 40s 兜底（自动重连的 pending connect 超时为 35s，正常超时回调会更早触发 scheduleReconnectAfterDrop）
                self.nextReconnectAt = now.addingTimeInterval(40.0)
                self.statusText = "正在自动重连 \(target.name)…"
                self.connectInternal(candidate: target, isAuto: true)
            }
        }
    }

    var sampleAgeSeconds: TimeInterval {
        guard let last = lastSampleAt else { return 999 }
        return Date().timeIntervalSince(last)
    }

    func startScan() {
        if isDemoScale { disconnectDemoOnly() }
        candidates.removeAll()
        transport.scan()
        isScanning = true
        // 25 秒自动停止全量扫描，避免切走后后台无限扫描占用 BLE 射频
        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard let self, !Task.isCancelled, self.isScanning, !self.isConnected else { return }
            self.stopScan()
        }
    }

    func stopScan() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        transport.stopScan()
        isScanning = false
    }

    func connect(candidate: DirectScaleCandidate) {
        userManualDisconnect = false
        rememberedCandidate = candidate
        reconnectFailureCount = 0
        nextReconnectAt = .distantFuture
        onDirectScaleRemembered?(candidate)
        connectInternal(candidate: candidate, isAuto: false)
    }

    /// 咖啡机开始扫描/连接/自动重连时调用：暂停秤的「后台自动重连」让出射频与 GATT 连接调度。
    /// 不打断用户手动点的连秤（connectingIsAuto == false），也不断开已经连好的秤。
    func pauseAutoConnectForMachineBLE() {
        guard !isConnected, !isDemoScale else { return }
        let now = Date()
        machineBLEPauseUntil = now.addingTimeInterval(BleConnectionPolicy.scaleAutoConnectYieldSeconds)
        nextReconnectAt = max(nextReconnectAt, machineBLEPauseUntil)
        if connectingIsAuto {
            connectAttempt += 1
            connectingIsAuto = false
            connectingCandidateID = nil
            transport.disconnect()
            // transport.disconnect() 同步触发 onDisconnected -> scheduleReconnectAfterDrop，已遵守 machineBLEPauseUntil
            nextReconnectAt = machineBLEPauseUntil
            statusText = "咖啡机连接/扫描优先，电子秤稍后自动重连"
        } else if transport.isAutoSearching {
            transport.cancelAutoSearchOnly()
        }
    }

    private func connectInternal(candidate: DirectScaleCandidate, isAuto: Bool) {
        disconnectDemoOnly()
        stopAcaiaSession()
        acaiaLivenessNotice = nil
        pendingAdvertisedName = candidate.name
        connectAttempt += 1
        connectingIsAuto = isAuto
        let myAttempt = connectAttempt
        isScanning = false
        kind = candidate.kind
        isConnected = false
        connectedName = candidate.name
        lastSampleAt = nil
        connectingCandidateID = candidate.id
        statusText = "正在连接 \(candidate.name)（信号 \(candidate.rssi) dBm）…"
        transport.connect(candidate: candidate)

        // 手动连接：18 秒超时保护；自动重连：给 iOS pending connect 35 秒挂起等待窗口（秤开机广播时系统会立即连上），到期未上线再退避重试
        let timeoutNs: UInt64 = isAuto ? 35_000_000_000 : 18_000_000_000
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard let self, !Task.isCancelled else { return }
            guard self.connectAttempt == myAttempt, !self.isConnected else { return }
            self.transport.disconnect()
            self.connectingCandidateID = nil
            if isAuto {
                // transport.disconnect() 会同步触发 onDisconnected，外层异步调度 scheduleReconnectAfterDrop
                self.statusText = "秤尚未上线，继续自动搜索 \(candidate.name)…"
            } else {
                let brand = candidate.kind == .acaia ? "Acaia" : (candidate.kind == .bookoo ? "BOOKOO" : "泰摩")
                if candidate.rssi <= -85 {
                    self.statusText = "连接超时：信号偏弱（\(candidate.rssi) dBm）。请把手机靠近电子秤 1 米内、关闭 \(brand) 官方 App 后重试"
                } else {
                    self.statusText = "连接超时：请确认电子秤已开机、未连接 \(brand) 官方 App 或其他手机（若弹出蓝牙配对框请点允许）"
                }
            }
        }
    }

    func connectDemoScale(kind: DirectScaleKind = .bookoo) {
        userManualDisconnect = true
        rememberedCandidate = nil
        nextReconnectAt = .distantFuture
        connectAttempt += 1
        connectingCandidateID = nil
        stopAcaiaSession()
        transport.disconnect()
        isDemoScale = true
        demoKind = kind
        self.kind = kind
        isConnected = true
        isScanning = false
        switch kind {
        case .bookoo: connectedName = "BOOKOO 演示直连秤"
        case .acaia: connectedName = "Acaia 演示直连秤"
        default: connectedName = "黑镜 ESP 演示直连秤"
        }
        weightG = 0
        demoCupWeightG = 0
        softwareTareOffsetG = 0
        isSoftwareTareActive = false
        lastRawWeightG = 0
        flowMlS = 0
        batteryPercent = 100
        lastSampleAt = Date()
        statusText = "演示直连秤已连接（支持自动去皮验证）"
    }

    func disconnect() {
        userManualDisconnect = true
        rememberedCandidate = nil
        nextReconnectAt = .distantFuture
        connectAttempt += 1
        connectingCandidateID = nil
        stopAcaiaSession()
        if isDemoScale { disconnectDemoOnly(); return }
        transport.disconnect()
        isConnected = false
        isScanning = false
        connectedName = ""
        lastSampleAt = nil
        lastRawWeightG = 0
        softwareTareOffsetG = 0
        isSoftwareTareActive = false
        statusText = "未连接直连电子秤"
    }

    private func disconnectDemoOnly() {
        stopAcaiaSession()
        guard isDemoScale else { return }
        isDemoScale = false
        isConnected = false
        connectedName = ""
        lastSampleAt = nil
        lastRawWeightG = 0
        softwareTareOffsetG = 0
        isSoftwareTareActive = false
        statusText = "未连接直连电子秤"
    }

    private func didBecomeReady(kind: DirectScaleKind) {
        self.kind = kind
        reconnectFailureCount = 0
        nextReconnectAt = .distantFuture
        isConnected = true
        isDemoScale = false
        isScanning = false
        connectingCandidateID = nil
        timemoreStream.reset()
        lastTareVerified = false
        if kind == .acaia {
            let prof = AcaiaModelProfile(advertisedName: pendingAdvertisedName) ?? .pearlOrLunar
            statusText = "Acaia \(prof.shortTitle) 已连接，正在握手…"
            startAcaiaSession()
            return
        }
        statusText = "\(kind.title) 已连接"
        let intervals = BookooCodec.initializationIntervals
        Task { [weak self] in
            guard let self else { return }
            if kind == .bookoo {
                for (idx, item) in BookooCodec.initialization.enumerated() {
                    guard self.isConnected else { return }
                    let ms = idx < intervals.count ? intervals[idx] : item.delayMs
                    try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                    guard !Task.isCancelled, self.isConnected else { return }
                    self.transport.write(item.data)
                }
            } else {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard self.isConnected else { return }
                self.transport.write(TimemoreCodec.readBattery)
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard self.isConnected else { return }
                self.transport.write(TimemoreCodec.readUnit)
            }
        }
    }

    private func handleValue(_ data: Data) {
        if kind == .bookoo {
            guard let s = BookooCodec.decode(data) else { return }
            lastRawWeightG = s.weightG
            weightG = s.weightG - softwareTareOffsetG
            flowMlS = s.flowMlS
            if let b = s.batteryPercent { batteryPercent = b }
            lastSampleAt = Date()
        } else if kind == .acaia {
            guard var session = acaiaSession else { return }
            let outs = session.receive(data, nowMs: Self.monotonicMs())
            acaiaSession = session
            emitAcaiaOutputs(outs)
        } else {
            for msg in timemoreStream.push(data) {
                switch msg {
                case .weight(let w, let f, _, let overloaded):
                    if !overloaded { lastRawWeightG = w; weightG = w - softwareTareOffsetG }
                    flowMlS = f
                    lastSampleAt = Date()
                case .battery(let pct): batteryPercent = pct
                case .unit: break
                case .ack(let cmd, let success):
                    if cmd == 0x0D { lastTareAckSuccess = success }
                case .unknown: break
                }
            }
        }
    }

    /// 发送去皮并验证新鲜零位（优先回执或接近 0g 的新样本），供手动和闭环启动前调用。
    /// OpenHOYI #365 软件去皮：只记录本地偏移基线，不向电子秤发送任何硬件清零指令。
    func performSoftwareTare() {
        softwareTareOffsetG = isDemoScale ? 0 : lastRawWeightG
        if isDemoScale { demoCupWeightG = 0 }
        weightG = 0
        isSoftwareTareActive = true
    }

    func clearSoftwareTare() {
        softwareTareOffsetG = 0
        isSoftwareTareActive = false
        weightG = lastRawWeightG
    }

    func tare() async -> Bool {
        lastTareVerified = false
        softwareTareOffsetG = 0
        isSoftwareTareActive = false
        if isDemoScale {
            demoCupWeightG = 0
            weightG = 0
            lastSampleAt = Date()
            lastTareVerified = true
            return true
        }
        guard isConnected else { return false }
        tareCounter += 1
        let mySeq = tareCounter
        lastTareAckSuccess = false
        let started = Date()
        let tareCmd: Data
        switch kind {
        case .timemoreESP:
            tareCmd = TimemoreCodec.tareESP
        case .timemoreStandard:
            tareCmd = TimemoreCodec.tareStandard
        case .bookoo:
            tareCmd = BookooCodec.tare
        case .acaia:
            acaiaFlow.reset()
            flowMlS = 0
            tareCmd = AcaiaScaleCodec.tare
        }
        transport.write(tareCmd)

        for _ in 0..<18 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if mySeq != tareCounter || !isConnected { return false }
            let age = Date().timeIntervalSince(lastSampleAt ?? .distantPast)
            let hasFresh = lastSampleAt.map { $0 >= started } ?? false
            if hasFresh && age < 2.0 && abs(weightG) <= 2.0 {
                lastTareVerified = true
                return true
            }
            if lastTareAckSuccess && abs(weightG) <= 3.0 {
                lastTareVerified = true
                return true
            }
        }
        if abs(weightG) <= 1.5 && sampleAgeSeconds < 1.2 {
            lastTareVerified = true
            return true
        }
        return false
    }

    private func stepDemoScale() {
        guard isDemoScale, let provider = machineWeightProvider else { return }
        let real = provider()
        demoCupWeightG += max(0, real.flow) * 0.92 * 0.15
        lastRawWeightG = demoCupWeightG
        weightG = demoCupWeightG - softwareTareOffsetG + Double.random(in: -0.03...0.03)
        flowMlS = max(0, real.flow)
        lastSampleAt = Date()
    }

    // MARK: - Acaia Open Protocol 会话驱动

    private static func monotonicMs() -> Int {
        Int(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    private func startAcaiaSession() {
        stopAcaiaSession()
        acaiaFlow.reset()
        let advName = pendingAdvertisedName
        let profile = AcaiaModelProfile(advertisedName: advName) ?? .pearlOrLunar
        var session = AcaiaSessionCore(model: profile,
                                       sendsHeartbeat: AcaiaModelProfile.needsHeartbeat(advertisedName: advName))
        let initial = session.start(nowMs: Self.monotonicMs())
        acaiaSession = session
        emitAcaiaOutputs(initial)

        let profTitle = profile.shortTitle
        // 3 秒检查：若已收到有效帧但尚未下发重量项（例如先回电量/按键帧），同步把「正在握手」更新为已连上
        acaiaHintTasks.append(Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard let self, self.isConnected, self.kind == .acaia, !self.isDemoScale else { return }
            let cnt = self.acaiaSession?.receivedValidFrameCount ?? 0
            if cnt > 0, !self.acaiaHandshakeAnnounced {
                self.acaiaHandshakeAnnounced = true
                self.statusText = "Acaia \(profTitle) 已连接 · 实时数据正常"
            }
        })
        // 4.2 秒检查：一帧都没收到时给出明确可操作排查提示（不中断官方规范每秒 IDENTIFY 重试与 5s 活性判定）
        acaiaHintTasks.append(Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 4_200_000_000) } catch { return }
            guard let self, self.isConnected, self.kind == .acaia, !self.isDemoScale else { return }
            let cnt = self.acaiaSession?.receivedValidFrameCount ?? 0
            if cnt == 0, self.statusText.contains("正在握手") {
                self.statusText = "已连上 Acaia 蓝牙但还没收到数据帧（正在每秒重试握手）：请确认秤已唤醒亮屏（非休眠）、bt_SEt 蓝牙为 On、官方 App 已彻底退出；若手机弹出系统配对框请立即点「配对」，若此前在 iPhone 系统蓝牙里配对异常，可在系统蓝牙中忽略此设备后重连"
            }
        })

        acaiaSessionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.isConnected, self.kind == .acaia, !self.isDemoScale else { return }
                self.tickAcaiaSession()
            }
        }
    }

    private func tickAcaiaSession() {
        guard kind == .acaia, isConnected, !isDemoScale, var session = acaiaSession else { return }
        let outs = session.advance(nowMs: Self.monotonicMs())
        acaiaSession = session
        emitAcaiaOutputs(outs)
    }

    private func emitAcaiaOutputs(_ outputs: [AcaiaSessionOutput]) {
        for out in outputs {
            switch out {
            case .send(let data):
                transport.write(data)
            case .weight(let reading):
                let w = reading.weightG
                lastRawWeightG = w
                weightG = w - softwareTareOffsetG
                flowMlS = max(0, acaiaFlow.addSample(time: Date().timeIntervalSince1970, weightG: w))
                lastSampleAt = Date()
                if !acaiaHandshakeAnnounced {
                    acaiaHandshakeAnnounced = true
                    let title = AcaiaModelProfile(advertisedName: pendingAdvertisedName)?.shortTitle ?? "Acaia"
                    statusText = "Acaia \(title) 已连接 · 实时数据正常"
                }
            case .battery(let pct):
                if pct >= 0 && pct <= 100 {
                    batteryPercent = pct
                }
            case .lost:
                // 官方规范第 4 节：连续 5 秒没有收到任何有效帧，视为连接丢失并主动断开。
                let msg = "Acaia 超过 5 秒未收到数据已断开（请检查秤是否休眠关机、bt_SEt 蓝牙是否为 On，或被官方 App 占用）"
                acaiaLivenessNotice = msg
                statusText = msg
                stopAcaiaSession()
                transport.disconnect()
                isConnected = false
                return
            }
        }
    }

    private func stopAcaiaSession() {
        acaiaSessionTask?.cancel()
        acaiaSessionTask = nil
        acaiaHintTasks.forEach { $0.cancel() }
        acaiaHintTasks.removeAll()
        acaiaSession = nil
        acaiaHandshakeAnnounced = false
        acaiaFlow.reset()
    }
}
