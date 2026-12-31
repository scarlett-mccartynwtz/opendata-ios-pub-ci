import SwiftUI
import OpenDATACore

struct ScaleView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var scale: DirectScaleManager
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.colorScheme) private var scheme

    private var scaleBridgeOn: Bool { (machine.integrationFlags & 0x04) != 0 }
    private var useDirect: Bool { scale.isConnected }

    private var liveWeightText: String {
        let w = useDirect ? scale.weightG : model.rawBridgeWeightG()
        if w < 0 { return String(format: "%.1f", w) }
        return String(format: "%.1f", w)
    }

    private var liveFlowText: String {
        let f: Double
        if useDirect {
            f = (scale.sampleAgeSeconds.isFinite && scale.sampleAgeSeconds <= 1.5) ? max(0, scale.flowMlS) : 0
        } else {
            f = model.currentDisplayFlowMlS()
        }
        return String(format: "%.2f", f)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width >= 680
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        if wide {
                            HStack(alignment: .top, spacing: 16) {
                                VStack(spacing: 14) {
                                    liveWeightCard
                                    bridgeCard
                                }
                                .frame(maxWidth: .infinity)
                                VStack(spacing: 14) {
                                    directCard
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            VStack(spacing: 14) {
                                liveWeightCard
                                directCard
                                bridgeCard
                            }
                        }
                    }
                    .padding(EdgeInsets(top: wide ? 10 : 8, leading: wide ? 18 : 14, bottom: 28, trailing: wide ? 18 : 14))
                    .frame(maxWidth: 1100, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(Theme.studioPage(scheme).ignoresSafeArea())
            }
            .background(Theme.studioPage(scheme))
            .navigationBarHidden(true)
            .onDisappear {
                if scale.isScanning { scale.stopScan() }
            }
            .onAppear {
                scale.machineWeightProvider = { [weak machine] in
                    guard let machine else { return (0, 0) }
                    return (model.rawBridgeWeightG(), machine.telemetry.weightRateG)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("电子秤")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(Theme.studioInk(scheme))
                Text("手机直连 BLE 秤（优先）与 DATA-S 机身桥接秤")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.studioMuted(scheme))
            }
            Spacer(minLength: 0)
            if scale.isConnected {
                pillLabel(text: scale.isDemoScale ? "演示中" : "直连已连接", on: true)
            } else if (scaleBridgeOn || model.bridgeScaleLinkActive || machine.connectedScaleName != nil) && machine.isConnected {
                pillLabel(text: "机身桥接中", on: true)
            }
        }
        .padding(.horizontal, 2)
    }

    private func pillLabel(text: String, on: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(on ? Theme.readyGreen : Theme.studioMuted(scheme)).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.actionIdleBg(scheme))
        .clipShape(Capsule())
    }

    private var liveWeightCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实时液重")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.studioMuted(scheme))
                Text(useDirect ? "· 手机直连秤" : "· 机身桥接秤")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.studioMuted(scheme))
                Spacer(minLength: 0)
                if let b = scale.batteryPercent, scale.isConnected {
                    Text("电量 \(b)%")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.studioMuted(scheme))
                }
            }

            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(liveWeightText)
                    .font(.system(size: 68, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(Theme.studioInk(scheme))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("g")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(Theme.studioMuted(scheme))
                Spacer(minLength: 0)
            }

            HStack {
                Text("流速 \(liveFlowText) ml/s")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundColor(Theme.studioMuted(scheme))
                if useDirect, let at = scale.lastSampleAt {
                    Text(Date().timeIntervalSince(at) < 3 ? "· 数据实时刷新中" : "· 读数已超过 3 秒未更新")
                        .font(.system(size: 11))
                        .foregroundColor(Date().timeIntervalSince(at) < 3 ? Theme.readyGreen : Theme.weightOrange)
                }
                Spacer(minLength: 0)
            }

            Text(scale.statusText)
                .font(.system(size: 12))
                .foregroundColor(scale.isConnected ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                .fixedSize(horizontal: false, vertical: true)

            if scale.isConnected {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            let ok = await scale.tare()
                            model.showToast(ok ? "电子秤去皮成功" : "去皮未完成或超时")
                        }
                    } label: {
                        Text("去皮 (Tare)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Theme.studioOnPrimary(scheme))
                            .frame(maxWidth: .infinity).frame(height: 42)
                            .background(Theme.studioPrimary(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        scale.performSoftwareTare()
                        model.showToast("软件去皮已生效（未发送硬件指令）")
                    } label: {
                        Text("软件去皮")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.studioPrimary(scheme))
                            .frame(maxWidth: .infinity).frame(height: 42)
                            .background(Theme.studioPrimary(scheme).opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if scale.isSoftwareTareActive {
                    HStack {
                        Label("软件去皮生效中（偏移 \(String(format: "%.1f", scale.softwareTareOffsetG))g）", systemImage: "scalemass")
                            .font(.caption2).foregroundStyle(Theme.muted)
                        Spacer()
                        Button("恢复硬件读数") { scale.clearSoftwareTare() }.font(.caption.bold())
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        scale.disconnect()
                    } label: {
                        Text("断开")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.dangerRed)
                            .frame(width: 92).frame(height: 42)
                            .background(Theme.actionIdleBg(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .studioCardStyle(scheme: scheme, radius: 18)
    }

    private var directCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("手机直连电子秤（BLE）")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                Spacer(minLength: 0)
                Button {
                    if scale.isScanning { scale.stopScan() } else { scale.startScan() }
                } label: {
                    Text(scale.isScanning ? "停止" : "扫描")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(scale.isScanning ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme))
                        .padding(.horizontal, 16).frame(height: 32)
                        .background(scale.isScanning ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Text("支持 Acaia（Lunar / Pearl / Pearl S / Pyxis / Onyx / Cinco 等官方开放协议机型）、泰摩黑镜 ESP / 泰摩标准款、BOOKOO（公开协议）。连接时请关闭对应官方 App 以免抢占蓝牙；Acaia 秤需先在秤设置里把蓝牙 bt_SEt 设为 On；BOOKOO 若弹出系统配对框请点「允许/配对」。")
                .font(.system(size: 12))
                .foregroundColor(Theme.studioMuted(scheme))
                .fixedSize(horizontal: false, vertical: true)

            if scale.candidates.isEmpty {
                HStack(spacing: 8) {
                    if scale.isScanning { ProgressView().scaleEffect(0.8) }
                    Text(scale.isScanning ? "正在扫描附近电子秤…" : "尚未发现电子秤，请给秤开机后点「扫描」")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }

            ForEach(scale.candidates) { c in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(c.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Theme.studioInk(scheme))
                                .lineLimit(1)
                            if c.rssi <= -85 {
                                Text("信号弱")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(Theme.weightOrange)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Theme.studioSelected(scheme))
                                    .clipShape(Capsule())
                            }
                        }
                        let rssiText = "信号 \(c.rssi) dBm"
                        let rssiHint = c.rssi <= -85 ? "（建议靠近秤）" : ""
                        Text("\(kindLabel(c.kind)) · \(rssiText)\(rssiHint)")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.studioMuted(scheme))
                    }
                    Spacer(minLength: 6)
                    if scale.isConnected && scale.connectedName == c.name {
                        Button { scale.disconnect() } label: {
                            Text("已连接 · 断开")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Theme.studioOnPrimary(scheme))
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(Theme.studioPrimary(scheme))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if scale.connectingCandidateID == c.id {
                        Button { scale.disconnect() } label: {
                            Text("取消连接")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Theme.studioInk(scheme))
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(Theme.actionIdleBg(scheme))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            scale.connect(candidate: c)
                        } label: {
                            Text("连接")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Theme.studioOnPrimary(scheme))
                                .padding(.horizontal, 18).frame(height: 34)
                                .background(Theme.studioPrimary(scheme))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .background(Theme.studioPage(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button {
                scale.connectDemoScale(kind: .timemoreESP)
            } label: {
                Text("连接演示电子秤（无需硬件测试）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.studioInk(scheme))
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .studioCardStyle(scheme: scheme, radius: 18)
    }

    private var bridgeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("咖啡机桥接电子秤（走机器通道）")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.studioInk(scheme))
            Text("电子秤可绑在 DATA-S 机身上，由机器代为连接电子秤，手机读取桥接重量并支持到液重自停（自动匹配 1412/1415）：")
                .font(.system(size: 12))
                .foregroundColor(Theme.studioMuted(scheme))
                .fixedSize(horizontal: false, vertical: true)

            Button {
                model.connectBridgeScaleFlow()
            } label: {
                HStack(spacing: 8) {
                    if model.isConnectingBridgeScale { ProgressView().tint(Theme.studioInk(scheme)) }
                    Text(model.isConnectingBridgeScale ? "正在搜秤并连接机身…" : "一键连接桥接秤（自动开桥接+搜秤+连接）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.studioInk(scheme))
                }
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Theme.actionIdleBg(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.isConnectingBridgeScale || !machine.isConnected)

            HStack(spacing: 12) {
                Button {
                    model.runAsyncAction("扫描秤") { try await machine.scanMachineScales() }
                } label: {
                    Text("扫描机身附近秤")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                if !machine.foundScaleNames.isEmpty {
                    Text("找到 \(machine.foundScaleNames.count) 个")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                Spacer(minLength: 0)
            }

            ForEach(machine.foundScaleNames, id: \.self) { name in
                HStack {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        model.runAsyncAction("连接秤") { try await machine.connectMachineScale(named: name) }
                    } label: {
                        Text("通过机器连接")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.studioOnPrimary(scheme))
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(Theme.studioPrimary(scheme))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let cname = machine.connectedScaleName, !cname.isEmpty {
                HStack {
                    Text("机身已连秤：\(cname)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.readyGreen)
                    Spacer(minLength: 8)
                    Button("断开机身桥秤") {
                        model.runAsyncAction("断开秤") { try await machine.disconnectMachineScale() }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.dangerRed)
                    .buttonStyle(.plain)
                }
            }

            Picker("液重寄存器来源", selection: $model.settings.weightSource) {
                ForEach(WeightRegisterSource.allCases, id: \.self) { src in
                    Text(src.label).tag(src)
                }
            }
            .tint(Theme.studioInk(scheme))
            .font(.system(size: 13))
        }
        .padding(16)
        .studioCardStyle(scheme: scheme, radius: 18)
    }

    private func kindLabel(_ k: DirectScaleKind) -> String {
        switch k {
        case .timemoreESP: return "泰摩黑镜 ESP"
        case .timemoreStandard: return "泰摩标准款"
        case .bookoo: return "BOOKOO"
        case .acaia: return "Acaia"
        }
    }
}
