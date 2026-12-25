import CoreBluetooth
import DogWalkCore
import SwiftData
import SwiftUI
import UIKit

struct CollarSettingsView: View {
    @AppStorage("collar.leashMeters") private var leashMeters = 0.0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(CollarBLEManager.self) private var collar

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]

    @State private var finderInput = ""
    @State private var showFinderConfirm = false
    @State private var showUnpairConfirm = false
    @State private var simulatedWalkToOpen: WalkEntity?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            // 1. 蓝牙状态提醒
            if collar.connectionState == .bluetoothUnavailable || collar.connectionState == .unauthorized {
                bluetoothWarningSection
            }

            // 2. 已配对项圈卡片与控制
            if collar.isPaired {
                pairedCollarSection(bindSettings: $bindSettings)
                if collar.isWatch4 { finderSection }
            }

            // 3. 扫描并配对附近 StickS3 项圈
            scanSection

            // 4. 配对与离线双轨使用指南
            guideSection

            // 5. DEBUG 模拟双轨预览
            #if DEBUG
            debugPreviewSection
            #endif
        }
        .navigationTitle("蓝牙项圈")
        .onChange(of: settings.pairedCollarDogID) { _, _ in WalkSessionManager.shared.syncDogsCatalogToWatch() }
        .onChange(of: settings.collarAutoStartWalkEnabled) { _, _ in WalkSessionManager.shared.syncDogsCatalogToWatch() }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $simulatedWalkToOpen) { walk in
            WalkDetailView(walk: walk)
        }
        .onAppear {
            collar.ensureCentralInitialized()
            if collar.isPaired && !collar.isConnected {
                collar.connectToPairedCollarIfNeeded()
            } else if !collar.isPaired && collar.bluetoothState == .poweredOn {
                collar.startScan()
            }
        }
        .onChange(of: collar.bluetoothState) { _, state in
            if state == .poweredOn && !collar.isPaired && !collar.isScanning { collar.startScan() }
        }
        .onDisappear {
            collar.stopScan()
            finderInput = ""
        }
        .onChange(of: settings.pairedCollarPeripheralID) { _, _ in
            finderInput = ""
            showFinderConfirm = false
        }
        .confirmationDialog("解除绑定此项圈？", isPresented: $showUnpairConfirm, titleVisibility: .visible) {
            Button("断开并解除绑定", role: .destructive) {
                collar.unpairCollar()
            }
            Button("仅断开当前连接") {
                collar.disconnectCollar(keepPairing: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已同步的散步记录会保留。解绑不会清除离线寻主电话，如需转交项圈，请先移除号码。")
        }
    }

    private var finderSection: some View {
        Section {
            if let enabled = collar.hasFinder {
                LabeledContent("寻主牌", value: enabled ? "已显示电话" : "未设置")
                TextField("联系电话（可含国际区号）", text: $finderInput)
                    .keyboardType(.phonePad).privacySensitive()
                Button(enabled ? "更新项圈上的电话" : "在项圈上显示电话") { showFinderConfirm = true }
                    .disabled(!collar.canSetFinder || CollarFinder.packet(finderInput) == nil)
                    .alert("在项圈上公开这个号码？", isPresented: $showFinderConfirm) {
                        Button("取消", role: .cancel) {}
                        Button("确认显示") { collar.setFinder(finderInput); finderInput = "" }
                    } message: {
                        Text("\(finderInput)\n任何能看到项圈 App 的人都能读到。")
                    }
                if enabled {
                    Button("从项圈移除电话", role: .destructive) { collar.setFinder(nil); finderInput = "" }
                        .disabled(!collar.canSetFinder)
                }
            } else {
                Text("连接支持寻主牌的 Watch4（0.7 及以上）后即可设置。")
            }
            if let note = collar.finderNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Label("走失联系", systemImage: "phone.circle")
        } footer: {
            Text("7 至 15 位数字。号码仅保存在项圈，离线时也会显示。转交或解绑前请先移除。")
        }
    }

    // MARK: - Bluetooth Warning

    private var bluetoothWarningSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: collar.connectionState == .unauthorized ? "hand.raised.slash.fill" : "bolt.horizontal.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(collar.connectionState == .unauthorized ? "需要蓝牙权限" : "手机蓝牙未开启")
                        .font(.subheadline.weight(.semibold))
                    Text(collar.connectionState == .unauthorized
                         ? "请前往系统「设置 → 隐私与安全性 → 蓝牙」开启「带狗去」的蓝牙权限。"
                         : "请先在系统控制中心打开蓝牙，才能扫描与自动重连项圈。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if collar.connectionState == .unauthorized {
                        Button("前往系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Paired Collar Section

    @ViewBuilder
    private func pairedCollarSection(bindSettings: Bindable<AppSettingsStore>) -> some View {
        Section("已配对项圈") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(collar.isConnected ? Color.orange.opacity(0.16) : palette.innerChip)
                            .frame(width: 44, height: 44)
                        Image(systemName: collar.isConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(collar.isConnected ? .orange : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(settings.pairedCollarName.isEmpty ? "DogWalk-Collar" : settings.pairedCollarName)
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 8, height: 8)
                            Text(collar.recordingLabel)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    Spacer()

                    if let battery = collar.batteryPct {
                        Label("约 \(battery)%", systemImage: batterySymbol(for: battery))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(batteryColor(for: battery).opacity(0.15), in: Capsule())
                            .foregroundStyle(batteryColor(for: battery))
                    }
                }

                if let status = collar.liveStatus {
                    let fixed = status.gpsFix.hasFix && (collar.gpsDiagnostic == nil || collar.gpsDiagnostic == .receiving)
                    let gpsLabel = collar.gpsDiagnostic?.label(fix: status.gpsFix) ?? status.gpsFix.displayName
                    HStack(spacing: 8) {
                        telemetryPill(
                            icon: fixed ? "location.fill" : "location.slash",
                            text: fixed ? "\(gpsLabel) · \(status.satellites)星" : gpsLabel,
                            tint: fixed ? palette.accent : .secondary
                        )
                        telemetryPill(
                            icon: "pawprint.fill",
                            text: status.activityState.displayName,
                            tint: .orange
                        )
                        if status.unsyncedCount > 0 {
                            telemetryPill(
                                icon: "tray.and.arrow.down.fill",
                                text: "待同步 \(status.unsyncedCount) 条",
                                tint: .blue
                            )
                        }
                    }
                }

                if let message = collar.gpsDiagnostic?.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                if case let .syncing(progress, idx, total) = collar.connectionState {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress, total: 1.0)
                            .tint(.orange)
                        Text("正在同步第 \(idx)/\(max(1, total)) 条离线轨迹…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if let lastSync = collar.lastSyncDate {
                    Text("最近同步：\(ChineseFormat.dateTime(lastSync))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let msg = collar.lastStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(palette.accent)
                }
                if let err = collar.lastErrorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 4)

            Picker("绑定狗狗", selection: bindSettings.pairedCollarDogID) {
                Text("跟随当前选中的狗狗").tag(Optional<UUID>.none)
                ForEach(dogs) { dog in
                    Text(dog.name).tag(Optional(dog.id))
                }
            }

            Toggle("手机或手表开遛时自动记录", isOn: bindSettings.collarAutoStartWalkEnabled)
            Toggle("连上后自动同步离线轨迹", isOn: bindSettings.collarAutoSyncEnabled)
            Picker("牵绳轨迹修正", selection: $leashMeters) {
                Text("关闭 · 自由活动").tag(0.0)
                ForEach([1, 2, 3, 5, 8, 10, 15], id: \.self) { length in
                    Text("绳长 \(length) 米").tag(Double(length))
                }
            }
            Text("仅在全程牵绳时开启。伸缩绳选最大放绳长度。同步时按主人位置约束轨迹，里程由项圈独立估算。已修正过的旧记录按当前绳长预览。")
                .font(.caption).foregroundStyle(.secondary)

            if collar.isConnected {
                Button {
                    collar.triggerManualSync()
                } label: {
                    Label("立即同步离线轨迹", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSyncing)

                if collar.supportsFind {
                    Button {
                        collar.beepCollar(seconds: 5)
                    } label: {
                        Label("蜂鸣寻狗（响铃亮屏 5 秒）", systemImage: "speaker.wave.3.fill")
                            .foregroundStyle(.orange)
                    }
                } else if collar.isWatch4 && settings.collarAutoStartWalkEnabled {
                    Text(collar.watchGrant == nil ? "正在获取项圈授权，请完成蓝牙配对" : "出发前请在 Apple Watch 确认项圈已授权")
                        .font(.caption)
                }
            } else {
                Button {
                    collar.connectToPairedCollarIfNeeded(explicit: true)
                } label: {
                    Label("立即重新连接项圈", systemImage: "bolt.horizontal.fill")
                }
            }

            Button("断开 / 解除绑定", role: .destructive) {
                showUnpairConfirm = true
            }
        }
    }

    // MARK: - Scan Section

    private var scanSection: some View {
        Section {
            HStack {
                Button {
                    if collar.isScanning {
                        collar.stopScan()
                    } else {
                        collar.startScan()
                    }
                } label: {
                    Label(
                        collar.isScanning ? "停止扫描" : "扫描附近项圈",
                        systemImage: collar.isScanning ? "stop.circle" : "dot.radiowaves.left.and.right"
                    )
                }
                Spacer()
                if collar.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if collar.discoveredCollars.isEmpty {
                Text(collar.isScanning
                     ? "正在按 DogWalk 服务 UUID 搜索附近广播中的 DogWalk-Collar-XXXX 设备…"
                     : "点击上方扫描按钮搜索已开机的 Watch4 或 StickS3 项圈。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(collar.discoveredCollars) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                if settings.pairedCollarPeripheralID == item.id.uuidString {
                                    Text("已配对")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.accent.opacity(0.15), in: Capsule())
                                        .foregroundStyle(palette.accent)
                                }
                            }

                            HStack(spacing: 8) {
                                Label("\(item.rssi) dBm", systemImage: signalSymbol(rssi: item.rssi))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                if let adv = item.advertisedInfo {
                                    Label("\(adv.batteryPct)%", systemImage: batterySymbol(for: Int(adv.batteryPct)))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(batteryColor(for: Int(adv.batteryPct)))
                                    Text(adv.mode.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if adv.unsyncedSessionCount > 0 {
                                        Text("\(adv.unsyncedSessionCount) 条离线")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }

                        Spacer()

                        Button(settings.pairedCollarPeripheralID == item.id.uuidString ? "连接" : "配对") {
                            collar.pair(
                                collar: item,
                                bindDogID: settings.pairedCollarDogID ?? settings.selectedDogID ?? dogs.first?.id
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("发现附近项圈")
        } footer: {
            Text("只显示带狗去项圈，Watch4 可能使用系统蓝牙名称。")
        }
    }

    // MARK: - Guide Section

    private var guideSection: some View {
        Section("配对与双轨融合说明") {
            guideRow(
                step: "1",
                title: "连接项圈",
                detail: "在项圈上允许蓝牙和定位，再在手机列表中选择设备并绑定狗狗。"
            )
            guideRow(
                step: "2",
                title: "手机或手表开遛",
                detail: "Watch4 首次需在手机配对，等 Apple Watch 显示「项圈已授权」。独立出行时请确认开遛和停止均已收到回执。StickS3 需要附近的 iPhone 联动。"
            )
            guideRow(
                step: "3",
                title: "在手机查看记录状态",
                detail: "项圈先记录运动，供电稳定后自动搜星。显示「仅记录运动」时仍可估算运动量，但没有狗狗的独立定位点。"
            )
        }
    }

    #if DEBUG
    private var debugPreviewSection: some View {
        Section {
            Button {
                let targetDog = settings.pairedCollarDogID ?? settings.selectedDogID ?? dogs.first?.id
                if let walk = collar.injectSimulatedDualTrackWalk(in: context, dogID: targetDog) {
                    simulatedWalkToOpen = walk
                }
            } label: {
                Label("生成一条模拟双轨散步（预览双轨迹）", systemImage: "wand.and.stars")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("开发调试（DEBUG）")
        } footer: {
            Text("生成一条深圳湾公园纯 WGS-84 双轨记录（经过真实 DWCK 二进制编码/CRC32 校验解码），直接进入详情页预览主人绿线 + 狗子橙线与活动强度统计。")
        }
    }
    #endif

    // MARK: - Helper Subviews

    private var isSyncing: Bool {
        if case .syncing = collar.connectionState { return true }
        return false
    }

    private var statusDotColor: Color {
        switch collar.connectionState {
        case .ready: .green
        case .walking: .orange
        case .syncing: .blue
        case .connecting, .discovering, .handshaking, .scanning: .yellow
        case .disconnected, .bluetoothUnavailable, .unauthorized: .gray
        }
    }

    private func batterySymbol(for pct: Int) -> String {
        switch pct {
        case 85...100: "battery.100percent"
        case 60..<85: "battery.75percent"
        case 35..<60: "battery.50percent"
        case 15..<35: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private func batteryColor(for pct: Int) -> Color {
        if pct <= 15 { return .red }
        if pct <= 30 { return .orange }
        return .green
    }

    private func signalSymbol(rssi: Int) -> String {
        if rssi >= -60 { return "wifi" }
        if rssi >= -75 { return "wifi" }
        return "wifi.exclamationmark"
    }

    private func telemetryPill(icon: String, text: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
    }

    private func guideRow(step: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(step)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.orange.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }
}
