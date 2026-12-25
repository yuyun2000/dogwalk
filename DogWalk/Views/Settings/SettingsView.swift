import AppIntents
import DogWalkCore
import HealthKit
import MapKit
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 设置主入口（清爽分层 Hub，告别冗长平铺表单）

struct SettingsView: View {
    @Binding var pendingImportPreview: ImportPreviewSummary?

    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session
    @Environment(AgentExportService.self) private var agentSync
    @Environment(WeatherService.self) private var weather
    @Environment(CloudSyncService.self) private var cloudSync
    @Environment(CollarBLEManager.self) private var collar

    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]

    @State private var showPrivacyPolicy = false
    @Environment(\.colorScheme) private var scheme

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: scheme)
    }

    private var activeReminderCount: Int {
        [
            settings.weatherTipEnabled,
            settings.autoEndGuardEnabled,
            settings.puppyCapAlertEnabled,
            settings.unwalkedReminderEnabled,
            settings.poopOverdueReminderEnabled
        ].filter { $0 }.count
    }

    var body: some View {
        NavigationStack {
            DogWalkList {
                // 1. 外观与 AI 界面定制
                Section("外观与 AI 定制") {
                    NavigationLink {
                        ThemeAndLayoutSettingsView()
                    } label: {
                        settingsHubRow(
                            icon: "paintpalette.fill",
                            iconColor: palette.accent,
                            title: "外观主题与 AI 界面定制",
                            subtitle: "\(settings.uiLayout.themeTokens?.customThemeName ?? settings.uiLayout.theme.displayName) · 预设、AI 配色与布局"
                        )
                    }
                }

                // 2. 遛狗、定位与设备
                Section("遛狗、定位与设备") {
                    Toggle(isOn: Binding(get: { settings.sportRecording }, set: { enabled in
                        settings.sportRecording = enabled
                        session.syncDogsCatalogToWatch()
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("运动模式", systemImage: "figure.run")
                            Text("提高定位频率，联动 Apple Watch 辅助定位。开启健康写入并授权后，手机开遛也可接收手表心率和动态能量。耗电更多。无论是否开启，允许运动与健身后，定位不佳时可按步行数据估距。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(session.isRecording)
                    if settings.sportRecording && session.isWatchAppInstalled {
                        LabeledContent("手表定位", value: session.watchFamily == .unknown
                                       ? "按实际精度调整" : session.watchFamily.rawValue + " · 自动")
                        if settings.hkWriteMode == .localOnly {
                            Text("仅本机记录时，从手机开始前请先打开手表 App。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        HomeAndRemindersSettingsView()
                    } label: {
                        settingsHubRow(
                            icon: "house.fill",
                            iconColor: .orange,
                            title: "常住地、天气与提醒",
                            subtitle: "\(settings.homeCoordinate != nil ? (settings.homeLabel.isEmpty ? "已设常住地" : settings.homeLabel) : "未设常住地") · 已开 \(activeReminderCount) 项提醒"
                        )
                    }

                    NavigationLink {
                        WatchAndShortcutsSettingsView()
                    } label: {
                        settingsHubRow(
                            icon: "applewatch",
                            iconColor: .indigo,
                            title: "Apple Watch 与快捷触发",
                            subtitle: session.isWatchReachable ? "手表已连接 · 支持操作按钮与 NFC" : (session.isWatchPaired ? "手表已配对（支持独立记录）" : "手机独立模式 · 支持快捷指令")
                        )
                    }

                    NavigationLink {
                        CollarSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            settingsIconBadge(systemName: "antenna.radiowaves.left.and.right", color: .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("蓝牙项圈")
                                    .font(.body)
                                    .foregroundStyle(palette.primaryText)
                                Text(collarRowSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(collarBadgeText)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(collarBadgeTint.opacity(0.15), in: Capsule())
                                .foregroundStyle(collarBadgeTint)
                        }
                        .padding(.vertical, 2)
                    }

                    NavigationLink {
                        HealthKitSettingsView()
                    } label: {
                        settingsHubRow(
                            icon: "heart.fill",
                            iconColor: .red,
                            title: "Apple 健康（HealthKit）",
                            subtitle: settings.hkWriteMode.shortName
                        )
                    }
                }

                // 3. 数据主权与进阶 Agent 生态
                Section("云同步、备份与 Agent") {
                    NavigationLink {
                        DataAndWalkersSettingsView(pendingImportPreview: $pendingImportPreview)
                    } label: {
                        settingsHubRow(
                            icon: "icloud.fill",
                            iconColor: .blue,
                            title: "iCloud 云同步、备份与遛狗人",
                            subtitle: "\(cloudSync.shortStatusText) · \(walkers.count) 位遛狗人"
                        )
                    }

                    NavigationLink {
                        AgentEcosystemSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            settingsIconBadge(systemName: "cpu", color: .teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Agent 同步目录与 MCP（进阶）")
                                    .font(.body)
                                Text(settings.agentSyncEnabled ? "已连接目录：\(settings.agentFolderName)" : "可选：对接 Mac 端 dogwalk-mcp / iCloud 目录")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !agentSync.pendingProposals.isEmpty {
                                Text("\(agentSync.pendingProposals.count)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.orange, in: Capsule())
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // 4. 关于与隐私
                Section("关于、隐私与支持") {
                    Button {
                        showPrivacyPolicy = true
                    } label: {
                        Label("隐私政策与数据边界", systemImage: "hand.raised.fill")
                    }

                    Link(destination: AppSettingsStore.publicPrivacyPolicyURL) {
                        Label("在线隐私政策网页", systemImage: "safari")
                    }

                    Link(destination: AppSettingsStore.publicSupportURL) {
                        Label("技术支持与联系开发者", systemImage: "envelope.open")
                    }

                    HStack {
                        Label("气象数据来源", systemImage: "cloud.sun.fill")
                            .foregroundStyle(.primary)
                        Spacer()
                        if let legalURL = weather.attributionLegalURL {
                            Link(" Weather", destination: legalURL)
                                .font(.footnote)
                        } else {
                            Text(" Weather")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    LabeledContent("开放数据格式", value: "DogWalk v\(DogWalkSchema.version)")

                    HStack {
                        Label("ICP 备案号", systemImage: "checkmark.seal")
                            .foregroundStyle(.primary)
                        Spacer()
                        Link(AppSettingsStore.icpFilingNumber, destination: AppSettingsStore.icpFilingURL)
                            .font(.footnote)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .sheet(isPresented: $showPrivacyPolicy) {
                PrivacyPolicyView()
            }
            .onChange(of: settings.hkWriteMode) { _, _ in session.syncDogsCatalogToWatch() }
            .onChange(of: settings.autoEndGuardEnabled) { _, _ in session.syncDogsCatalogToWatch() }
            .onChange(of: settings.puppyCapAlertEnabled) { _, _ in session.syncDogsCatalogToWatch() }
        }
    }

    private var collarRowSubtitle: String {
        if !collar.isPaired {
            return "点此扫描并配对，单独记录狗狗轨迹"
        }
        let name = settings.pairedCollarName.isEmpty ? "蓝牙项圈" : settings.pairedCollarName
        if collar.isConnected {
            if let pct = collar.batteryPct {
                return "\(name) · 电量 \(pct)% · 双轨测距就绪"
            }
            return "\(name) · 已连接"
        }
        return "\(name) · 回到蓝牙范围后自动重连同步"
    }

    private var collarBadgeText: String {
        if !collar.isPaired {
            return "未配对"
        }
        if collar.isConnected, let pct = collar.batteryPct {
            return "已连 \(pct)%"
        }
        return collar.connectionState.shortBadgeText
    }

    private var collarBadgeTint: Color {
        if !collar.isPaired { return .secondary }
        if collar.isConnected { return .green }
        return .orange
    }

    private func settingsHubRow(icon: String, iconColor: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            settingsIconBadge(systemName: icon, color: iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(palette.primaryText)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private func settingsIconBadge(systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color == palette.accent ? palette.onAccent : .white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - 二级页 1：常住地、天气与安全提醒

struct HomeAndRemindersSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session
    @Environment(AgentExportService.self) private var agentSync
    @Environment(WeatherService.self) private var weather

    @State private var showHomeMapPicker = false
    @State private var showClearHomeConfirm = false
    @State private var infoMessage: String?

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                var comps = DateComponents()
                comps.hour = settings.unwalkedReminderHour
                comps.minute = settings.unwalkedReminderMinute
                return ChineseFormat.calendar.date(from: comps) ?? .now
            },
            set: { newDate in
                let comps = ChineseFormat.calendar.dateComponents([.hour, .minute], from: newDate)
                settings.unwalkedReminderHour = comps.hour ?? 20
                settings.unwalkedReminderMinute = comps.minute ?? 30
            }
        )
    }

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            Section("常住地（地图标注、到家防忘关与隐私区）") {
                if let home = settings.homeCoordinate {
                    let displayCenter = home.mapDisplayCoordinate
                    Button {
                        showHomeMapPicker = true
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            Map(initialPosition: .region(MKCoordinateRegion(
                                center: displayCenter,
                                latitudinalMeters: 600,
                                longitudinalMeters: 600
                            )), interactionModes: []) {
                                Annotation(
                                    settings.homeLabel.isEmpty ? "家" : settings.homeLabel,
                                    coordinate: displayCenter
                                ) {
                                    HomeMapPinView()
                                }
                            }
                            .id("\(home.latitude)-\(home.longitude)")
                            .frame(height: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                            Text("点击地图微调位置")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(8)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

                    LabeledContent("常住地", value: settings.homeLabel.isEmpty ? "已设定坐标" : settings.homeLabel)
                    Button {
                        showHomeMapPicker = true
                    } label: {
                        Label("在地图上微调家的位置", systemImage: "map.fill")
                    }
                    Button("更新为当前定位") {
                        captureHomeLocation()
                    }
                    Button("清除常住地", role: .destructive) {
                        showClearHomeConfirm = true
                    }
                } else {
                    Button {
                        captureHomeLocation()
                    } label: {
                        Label("将当前位置设为家", systemImage: "location.fill")
                    }
                    Button {
                        showHomeMapPicker = true
                    } label: {
                        Label("在地图上选点设为家", systemImage: "house.fill")
                    }
                }

                Stepper("旅行自动建议阈值：\(Int(settings.tripDistanceThresholdKm)) 公里",
                        value: $bindSettings.tripDistanceThresholdKm,
                        in: 5...200,
                        step: 5)
            }

            Section {
                Toggle("Apple 天气与防烫爪 / 防冻爪提示", isOn: $bindSettings.weatherTipEnabled)
                Toggle("到家 / 静止忘关遛狗提醒", isOn: $bindSettings.autoEndGuardEnabled)
                Toggle("幼犬单次时长上限提醒", isOn: $bindSettings.puppyCapAlertEnabled)
            } header: {
                Text("出门安全护航")
            } footer: {
                Text("天气提示使用 Apple WeatherKit，仅按粗化至约 1.1 公里的区域坐标向 Apple 请求实时气温，可在上方随时关闭。")
            }

            Section("定时习惯提醒") {
                Toggle("每日未遛狗提醒", isOn: $bindSettings.unwalkedReminderEnabled)
                if settings.unwalkedReminderEnabled {
                    DatePicker("提醒时刻", selection: reminderTimeBinding, displayedComponents: .hourAndMinute)
                }
                Toggle("距上次便便过久提醒", isOn: $bindSettings.poopOverdueReminderEnabled)
                if settings.poopOverdueReminderEnabled {
                    Stepper("超过 \(settings.poopOverdueHours) 小时提醒", value: $bindSettings.poopOverdueHours, in: 6...36)
                }
            }
        }
        .navigationTitle("常住地与提醒")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showHomeMapPicker) {
            HomeLocationPickerSheet(
                initialCoordinate: settings.homeCoordinate,
                initialLabel: settings.homeLabel
            ) { coord, label in
                applyNewHome(coord: coord, label: label)
            }
        }
        .confirmationDialog("清除常住地坐标？", isPresented: $showClearHomeConfirm, titleVisibility: .visible) {
            Button("清除常住地", role: .destructive) {
                settings.clearHome()
                session.syncDogsCatalogToWatch()
                agentSync.scheduleSync(context: context, settings: settings)
                Task {
                    await weather.refreshIfNeeded(coordinate: nil, label: nil, force: true)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后，到家自动提醒将暂停，且 Agent「家附近隐私区」会自动降级为仅导出地名以防泄露住址。")
        }
        .alert("提示", isPresented: Binding(
            get: { infoMessage != nil },
            set: { if !$0 { infoMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(infoMessage ?? "")
        }
        .onChange(of: settings.weatherTipEnabled) { _, _ in
            Task {
                await weather.refreshIfNeeded(
                    coordinate: settings.homeCoordinate,
                    label: settings.homeLabel.isEmpty ? nil : settings.homeLabel,
                    force: true
                )
            }
        }
        .onChange(of: settings.unwalkedReminderEnabled) { _, _ in session.rescheduleReminders(context: context) }
        .onChange(of: settings.unwalkedReminderHour) { _, _ in session.rescheduleReminders(context: context) }
        .onChange(of: settings.unwalkedReminderMinute) { _, _ in session.rescheduleReminders(context: context) }
        .onChange(of: settings.poopOverdueReminderEnabled) { _, _ in session.rescheduleReminders(context: context) }
        .onChange(of: settings.poopOverdueHours) { _, _ in session.rescheduleReminders(context: context) }
    }

    private func captureHomeLocation() {
        session.requestSingleLocationForHome { coord, label in
            if let coord {
                applyNewHome(coord: coord, label: label)
            } else {
                infoMessage = label
            }
        }
    }

    private func applyNewHome(coord: GeoCoordinate, label: String) {
        settings.setHome(coordinate: coord, label: label)
        session.syncDogsCatalogToWatch()
        agentSync.scheduleSync(context: context, settings: settings)
        Task {
            await weather.refreshIfNeeded(coordinate: coord, label: label, force: true)
        }
        infoMessage = "已将常住地设为：\(label)。足迹地图已标出「家」并同步更新天气与隐私区。"
    }
}

// MARK: - 二级页 2：Apple Watch 与快捷指令

struct WatchAndShortcutsSettingsView: View {
    @Environment(WalkSessionManager.self) private var session

    var body: some View {
        DogWalkList {
            Section("Apple Watch 连接状态") {
                LabeledContent("状态") {
                    Text(session.isWatchReachable ? "已连接（实时镜像可用）" : (session.isWatchPaired ? "已配对（支持不带手机独立录）" : "未检测到配对"))
                        .foregroundStyle(session.isWatchReachable ? .green : .secondary)
                }
                Button("立即同步狗狗档案与手表布局") {
                    session.syncDogsCatalogToWatch()
                }
            }

            Section {
                ShortcutsLink()
                    .shortcutsLinkStyle(.automatic)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            } header: {
                Text("在「快捷指令」App 中查看")
            } footer: {
                Text("基于系统原生 App Intents，支持 iPhone / Watch Ultra 操作按钮、控制中心、锁屏按钮、Siri 语音与 NFC 贴纸自动化。")
            }

            Section("内置快捷动作") {
                shortcutRow(icon: "figure.walk", title: "开始遛狗", detail: "一键开遛，推荐绑到操作按钮或门口 NFC 贴纸。")
                shortcutRow(icon: "stop.circle", title: "结束遛狗", detail: "结束当前遛狗并返回时长、距离文本摘要。")
                shortcutRow(icon: "drop.fill", title: "记一次尿尿", detail: "遛狗中打在轨迹上；在家没开遛狗也能独立记入当天。")
                shortcutRow(icon: "leaf.fill", title: "记一次便便", detail: "支持可选 1–7 性状评分，适合阳台如厕训练。")
                shortcutRow(icon: "scalemass", title: "记录狗狗体重", detail: "语音或快捷指令快速录入体重（kg）。")
                shortcutRow(icon: "pawprint.fill", title: "查今日遛狗摘要 / 查上次便便时间", detail: "支持 Siri 语音问询或定时播报。")
            }

            Section("零摩擦玩法推荐") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. 门口牵引绳挂钩贴一张 NFC 标签").font(.subheadline.weight(.semibold))
                    Text("系统「快捷指令 → 自动化 → NFC」绑定「开始遛狗」，出门一碰即开录。").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("2. 控制中心加 3 个按钮").font(.subheadline.weight(.semibold))
                    Text("下滑控制中心 → 添加控制项 → 搜索「带狗去」，放入「开始遛狗」「记尿尿」「记便便」。").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("3. Apple Watch Ultra 操作按钮").font(.subheadline.weight(.semibold))
                    Text("Watch 设置 → 操作按钮 → 体能训练选「带狗去」，抬腕一按开遛，遛狗中再按快速记尿。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("手表与快捷触发")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func shortcutRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 二级页 3：Apple 健康（HealthKit）

struct HealthKitSettingsView: View {
    @Environment(AppSettingsStore.self) private var settings
    @Environment(HealthKitManager.self) private var health

    @State private var showHealthKitImport = false
    @State private var showHealthKitDisclosure = false
    @State private var infoMessage: String?

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            Section("授权与训练类型") {
                Button {
                    Task {
                        let ok = await health.requestAuthorization()
                        infoMessage = ok ? "Apple 健康授权窗口已完成。" : (health.lastError ?? "授权未完成。")
                    }
                } label: {
                    Label("授权读写 Apple 健康数据", systemImage: "heart.text.square")
                }

                Picker("写入训练类型", selection: $bindSettings.hkWriteMode) {
                    ForEach(HealthKitWorkoutWriteMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                if settings.hkWriteMode != .localOnly {
                    Text("请允许读取心率、读写动态能量。手机发起时，运动模式可唤醒手表采集。只保存设备采集的动态能量，不按心率估算千卡。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(settings.hkWriteMode.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("历史补录与隐私边界") {
                Text("从 Apple 健康补录的历史训练与手表读取的人端心率/训练标识均存放在独立的本机专属健康存储区，永不写入 iCloud（CloudKit）同步库，也不导出至 Agent 目录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    showHealthKitImport = true
                } label: {
                    Label("从 Apple 健康补录历史步行", systemImage: "square.and.arrow.down")
                }

                Button {
                    showHealthKitDisclosure = true
                } label: {
                    Label("Apple 健康数据说明与隐私边界", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("Apple 健康")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showHealthKitImport) {
            HealthKitImportSheet()
        }
        .sheet(isPresented: $showHealthKitDisclosure) {
            HealthKitDisclosureView()
        }
        .alert("提示", isPresented: Binding(
            get: { infoMessage != nil },
            set: { if !$0 { infoMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(infoMessage ?? "")
        }
    }
}

// MARK: - 二级页 4：iCloud 云同步、数据备份与遛狗人

struct DataAndWalkersSettingsView: View {
    @Binding var pendingImportPreview: ImportPreviewSummary?

    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(CloudSyncService.self) private var cloudSync
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]

    @State private var showImportFilePicker = false
    @State private var backupURLs: [URL] = []
    @State private var includeBackupMedia = true
    @State private var exportProgress: BackupTransferProgress?
    @State private var exportTask: Task<Void, Never>?
    @State private var isParsingImport = false
    @State private var parseTask: Task<Void, Never>?
    @State private var infoMessage: String?

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: cloudSync.statusSymbol)
                        .font(.title2)
                        .foregroundStyle(cloudSync.isHealthy ? .blue : .orange)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(cloudSync.shortStatusText)
                            .font(.subheadline.weight(.semibold))
                        Text(cloudSync.detailedStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let syncedAt = cloudSync.lastRemoteSyncDate {
                            Text("最近收到远端同步：\(ChineseFormat.dateTime(syncedAt))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)

                Toggle("开启 iCloud 跨设备自动同步", isOn: $bindSettings.iCloudSyncEnabled)

                Button {
                    Task { await cloudSync.refreshAccountStatus() }
                } label: {
                    Label("刷新 Apple 账号 / iCloud 状态", systemImage: "arrow.clockwise.icloud")
                }
            } header: {
                Text("iCloud 私有同步（自动绑定 Apple 账号）")
            } footer: {
                Text("开启后，普通遛狗记录和狗狗档案等可在同一 Apple 账号的设备间同步。Apple 健康补录和心率仅保存在本机。")
            }

            Section("多人遛狗署名") {
                NavigationLink {
                    WalkersManagerView()
                } label: {
                    LabeledContent("遛狗人列表", value: "\(walkers.count) 人")
                }
            }

            Section {
                Button {
                    showImportFilePicker = true
                } label: {
                    HStack {
                        Label("导入 .dogwalk 或 GPX 文件", systemImage: "tray.and.arrow.down")
                        Spacer()
                        if isParsingImport {
                            ProgressView()
                        }
                    }
                }
                .disabled(isParsingImport || exportTask != nil)

                Toggle("包含照片与头像", isOn: $includeBackupMedia)
                    .disabled(exportTask != nil)
                    .onChange(of: includeBackupMedia) { _, _ in
                        cleanupBackupFiles()
                    }

                if let progress = exportProgress {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: progress.fraction, total: 1.0)
                        HStack {
                            Text(progress.stageText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消", role: .destructive) {
                                exportTask?.cancel()
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        startStreamingExport()
                    } label: {
                        Label(includeBackupMedia ? "生成完整备份（流式 v2）" : "生成无图备份", systemImage: "externaldrive.badge.plus")
                    }
                    .disabled(isParsingImport)
                }

                if !backupURLs.isEmpty {
                    ShareLink(items: backupURLs) {
                        Label(backupURLs.count == 1 ? "保存或分享备份文件" : "一起保存全部 \(backupURLs.count) 个文件", systemImage: "square.and.arrow.up")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            } header: {
                Text("离线备份与导入")
            } footer: {
                Text(includeBackupMedia
                     ? "新版 v2 流式 .dogwalk 备份将照片以原始二进制分离存储，大幅降低导出与恢复时的内存峰值，并向下兼容历史 v1 分卷备份与 GPX。备份文件未加密，可能含精确路线、健康数据与照片，请妥善保管。"
                     : "无图备份仍可能含精确路线和健康数据，文件未加密。请另存照片和头像。")
            }
        }
        .navigationTitle("云同步与备份")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await cloudSync.refreshAccountStatus()
        }
        .onDisappear {
            exportTask?.cancel()
            exportTask = nil
            parseTask?.cancel()
            parseTask = nil
        }
        .fileImporter(
            isPresented: $showImportFilePicker,
            allowedContentTypes: [.json, .xml, UTType(filenameExtension: "dogwalk") ?? .data, UTType(filenameExtension: "gpx") ?? .xml],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                parseTask?.cancel()
                isParsingImport = true
                let container = context.container
                parseTask = Task {
                    defer {
                        isParsingImport = false
                        parseTask = nil
                    }
                    do {
                        let summary = try await TransferImportExportService.parseImportFileAsync(url: url, container: container)
                        pendingImportPreview = summary
                    } catch is CancellationError {
                        return
                    } catch {
                        infoMessage = "导入失败：\(error.localizedDescription)"
                    }
                }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { infoMessage != nil },
            set: { if !$0 { infoMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(infoMessage ?? "")
        }
    }

    private func cleanupBackupFiles() {
        let oldDirs = Set(backupURLs.map { $0.deletingLastPathComponent() })
        backupURLs = []
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        for dir in oldDirs {
            let path = dir.standardizedFileURL.path
            if path.hasPrefix(tempRoot), path != tempRoot {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private func startStreamingExport() {
        cleanupBackupFiles()
        let container = context.container
        let snapshot = settings.exportBackupSettings()
        let includeMedia = includeBackupMedia
        exportProgress = BackupTransferProgress(fraction: 0.01, stageText: "准备导出…")
        exportTask = Task {
            defer {
                exportTask = nil
                exportProgress = nil
            }
            do {
                let url = try await TransferImportExportService.exportStreamingBackupAsync(
                    container: container,
                    settingsSnapshot: snapshot,
                    includeMedia: includeMedia
                ) { progress in
                    self.exportProgress = progress
                }
                backupURLs = [url]
            } catch is CancellationError {
                infoMessage = "已取消备份生成。"
            } catch {
                infoMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - 隐私政策与数据主权说明页

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DogWalkList {
                Section("1. 本地优先与 iCloud 私有同步") {
                    Text("「带狗去」没有自建业务服务器，不要求注册独立账号，也不含任何第三方广告、统计、埋点或追踪 SDK。")
                    Text("默认开启 iCloud 私有同步。狗狗档案、普通遛狗轨迹、照片、排泄、体重和旅行日记等可同步到你的 CloudKit 私有空间。可在「云同步与备份」中关闭。同步不能替代完整备份。")
                }
                Section("2. 定位数据与 Apple 天气") {
                    Text("遛狗时用定位绘制路线、计算里程、提醒结束并查询地名。「足迹」查看附近地点和设置常住地时也可按需使用定位。")
                    Text("天气提示默认开启。App 将常住地或当前位置的经纬度四舍五入到小数点后两位后向 Apple WeatherKit 请求天气。可在「常住地与提醒」中关闭。")
                }
                Section("3. Apple 健康（HealthKit）与运动计步") {
                    Text("经授权后才会读取或写入 Apple 健康。从健康读取的历史训练、路线、训练标识、步数和平均心率单独保存在本机，排除在 App 的 CloudKit 同步与 Agent 目录之外。")
                    Text("经「运动与健身」授权后，手机或手表可在地下室等定位不佳时用系统计步估算步行距离。")
                }
                Section("4. 蓝牙项圈（可选）") {
                    Text("仅当你主动扫描或已配对兼容蓝牙项圈时才会请求蓝牙权限，用于近场同步狗狗运动与轨迹。若你主动设置走失寻主电话，该号码仅保存在项圈本地用于离线展示，应用不读取通讯录也不上传服务器。")
                }
                Section("5. AI 定制与 Agent 开放目录（可选）") {
                    Text("• 你可以通过「复制提示词 → 粘贴纯 JSON」方式借助任意外部 AI 定制界面与布局，App 不直连任何大模型服务器，也不向外部发送你的健康或位置数据；若你手动将内容粘贴给第三方 AI，请自行确认对方隐私政策。")
                    Text("若开启 Agent 同步目录，导出内容取决于你选择的数据类别和位置精度。精确模式可包含实际轨迹，请检查文件夹共享范围并设置家附近隐私区。")
                }
                Section("6. 费用、导出与删除权") {
                    Text("当前版本免费，无内购或订阅。")
                    Text("可删除记录或导出备份。.dogwalk 文件未加密，可能含路线、照片与本机健康数据。请妥善保管，卸载 App 不会删除已导出的文件。")
                }
                Section("7. 完整在线文本与联系我们") {
                    Link(destination: AppSettingsStore.publicPrivacyPolicyURL) {
                        Label("查看完整在线隐私政策", systemImage: "safari")
                    }
                    Link(destination: AppSettingsStore.publicSupportURL) {
                        Label("技术支持与隐私联系（\(AppSettingsStore.supportEmail)）", systemImage: "envelope")
                    }
                    Link(destination: AppSettingsStore.icpFilingURL) {
                        Label("ICP 备案：\(AppSettingsStore.icpFilingNumber)", systemImage: "checkmark.seal")
                    }
                }
            }
            .font(.subheadline)
            .navigationTitle("隐私政策与数据说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Apple 健康（HealthKit）显式披露说明页（Guideline 2.5.1）

struct HealthKitDisclosureView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DogWalkList {
                Section("读取的 Apple 健康（HealthKit）数据") {
                    Text("• 户外步行及其他户外体能训练与 GPS 路线：用于在你忘记打开本 App 时，手动补录历史遛狗或步行记录。")
                    Text("• 人端心率与步行距离：仅作为遛狗者本人的运动参考展示，不代表狗狗的心率或真实奔跑里程。")
                }
                Section("写入的 Apple 健康（HealthKit）数据") {
                    Text("默认使用「其他训练」。活动圆环和有氧适能估算由 Apple 健康决定。")
                    Text("也可选择「户外步行」或「不写入 Apple 健康」。是否通过 iCloud 同步普通遛狗记录由你单独设置。")
                }
                Section("隐私与数据主权承诺") {
                    Text("无需注册独立账号，不接入第三方统计 SDK。")
                    Text("从 Apple 健康读取的数据保存在本机，不参与 App 的 CloudKit 同步和 Agent 导出。手动导出的 .dogwalk 备份可能含健康数据，请保存在可信位置。")
                }
            }
            .font(.subheadline)
            .navigationTitle("Apple 健康数据说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 从 Apple 健康补录历史步行

struct HealthKitImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(HealthKitManager.self) private var health
    @Environment(WalkSessionManager.self) private var session
    @Environment(AppSettingsStore.self) private var settings

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]
    @Query private var existingWalks: [WalkEntity]
    @Query private var localHealthLinks: [LocalHealthLinkEntity]
    @Query private var localHealthWalks: [LocalHealthWalkEntity]

    @State private var importingWorkoutID: UUID?
    @State private var importError: String?

    private var existingHKIDs: Set<UUID> {
        var ids = Set(existingWalks.compactMap(\.hkWorkoutID))
        ids.formUnion(localHealthLinks.compactMap(\.hkWorkoutID))
        ids.formUnion(localHealthWalks.compactMap(\.hkWorkoutID))
        return ids
    }

    var body: some View {
        NavigationStack {
            Group {
                if health.isLoading {
                    ProgressView("正在读取最近 30 天 Apple 健康记录…")
                } else if health.recentWalkingWorkouts.isEmpty {
                    ContentUnavailableView {
                        Label("未找到可补录的训练", systemImage: "heart.slash")
                    } description: {
                        Text(health.lastError ?? "请确认已授权读取 Apple 健康体能训练与路线，或先完成一次户外步行 / 遛狗。")
                    } actions: {
                        Button("授权并刷新 Apple 健康") {
                            Task {
                                _ = await health.requestAuthorization()
                                await health.loadRecentWalkingWorkouts(days: 30)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    DogWalkList(embedded: true) {
                        ForEach(health.recentWalkingWorkouts, id: \.uuid) { workout in
                            let imported = existingHKIDs.contains(workout.uuid)
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(ChineseFormat.dateTime(workout.startDate))
                                            .font(.subheadline.weight(.semibold))
                                        Text(workout.workoutActivityType == .walking ? "户外步行" : "其他训练")
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    let dist = health.distanceMeters(for: workout).map(ChineseFormat.distance) ?? "无距离"
                                    Text("\(ChineseFormat.duration(workout.duration)) · \(dist) · \(workout.sourceRevision.source.name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if imported {
                                    Text("已导入")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                } else if importingWorkoutID == workout.uuid {
                                    ProgressView()
                                } else {
                                    Button("导入") {
                                        Task { await importWorkout(workout) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dogWalkPage()
            .navigationTitle("从 Apple 健康补录")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await health.loadRecentWalkingWorkouts(days: 30)
            }
            .alert("补录失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func importWorkout(_ workout: HKWorkout) async {
        importingWorkoutID = workout.uuid
        defer { importingWorkoutID = nil }
        let activeDog = dogs.first { $0.id == settings.selectedDogID } ?? dogs.first ?? session.firstDog(name: "")
        let me = walkers.first(where: \.isMe) ?? walkers.first
        let dto = await health.convertToWalkDTO(
            workout,
            dogIDs: activeDog.map { [$0.id] } ?? [],
            walkerID: me?.id,
            walkerName: me?.name ?? "我"
        )
        let envelope = DogWalkTransferEnvelope(walks: [dto])
        do {
            _ = try TransferImportExportService.commitImport(
                envelope: envelope,
                overrideDogIDs: nil,
                overrideWalker: me,
                context: context
            )
            session.afterDataChanged(context: context)
        } catch {
            importError = error.localizedDescription
        }
    }
}

// MARK: - 遛狗人管理（多人预留接口）

struct WalkersManagerView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]

    @State private var showAdd = false
    @State private var name = ""

    var body: some View {
        DogWalkList {
            Section {
                ForEach(walkers) { w in
                    HStack {
                        Text(w.name)
                        Spacer()
                        if w.isMe {
                            Text("本人")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .deleteDisabled(w.isMe)
                }
                .onDelete { offsets in
                    for idx in offsets where !walkers[idx].isMe {
                        context.delete(walkers[idx])
                    }
                    _ = PersistenceHelper.save(context)
                }
            } footer: {
                Text("别人帮你遛狗后，将导出的 .dogwalk 或 GPX 文件发给你导入，即可标记对应的遛狗人。")
            }
        }
        .navigationTitle("遛狗人管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加遛狗人")
            }
        }
        .alert("添加遛狗人", isPresented: $showAdd) {
            TextField("例如：家人 / 朋友 / 寄养阿姨", text: $name)
            Button("添加") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                context.insert(WalkerEntity(name: trimmed, isMe: false))
                _ = PersistenceHelper.save(context)
                name = ""
            }
            Button("取消", role: .cancel) { name = "" }
        }
    }
}

// MARK: - Agent 开放读取配置与 inbox 提议审核页（进阶：对接 Mac 端 dogwalk-mcp / iCloud Drive）

struct AgentEcosystemSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(AgentExportService.self) private var agentSync

    @State private var showFolderPicker = false
    @State private var alertTitle = "提示"
    @State private var alertMessage: String?

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            Section {
                Toggle("开启 Agent 同步文件夹", isOn: $bindSettings.agentSyncEnabled)
                Button {
                    showFolderPicker = true
                } label: {
                    LabeledContent("同步目录") {
                        Text(settings.agentFolderName.isEmpty ? "点击选择文件夹" : settings.agentFolderName)
                            .foregroundStyle(settings.agentFolderName.isEmpty ? Color.accentColor : .secondary)
                    }
                }

                if settings.agentSyncEnabled && !settings.agentFolderName.isEmpty {
                    Button {
                        agentSync.syncNow(context: context, settings: settings)
                    } label: {
                        HStack {
                            Label("立即增量写出到目录", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if agentSync.isSyncing { ProgressView() }
                        }
                    }
                }

                if let last = settings.agentLastSyncDate {
                    LabeledContent("最近写出", value: ChineseFormat.dateTime(last))
                }
                if let err = agentSync.lastSyncError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("同步目录（推荐 iCloud Drive 或挂载的 NAS）")
            } footer: {
                Text("适合进阶用户配合 Mac 端 `dogwalk-mcp` 自动读写（通过 iCloud Drive 文件夹异步同步，安全遵守 iOS 沙盒规范）。普通用户无需配置目录，直接在「外观主题与 AI 界面定制」中复制提示词并粘贴 AI 返回的 JSON 即可。")
            }

            Section("同步目录中的 UI 提案权限") {
                Picker("目录提案模式", selection: $bindSettings.agentUIAuthority) {
                    ForEach(AgentUIAuthorityMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                Text(settings.agentUIAuthority.detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("位置隐私分级（防云端大模型泄露住址）") {
                Picker("脱敏模式", selection: $bindSettings.agentPrivacy.mode) {
                    ForEach(AgentPrivacyMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                Text(settings.agentPrivacy.mode.detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.agentPrivacy.mode == .homeRadius {
                    Stepper("家附近隐私半径：\(Int(settings.agentPrivacy.homeRadiusMeters)) 米",
                            value: $bindSettings.agentPrivacy.homeRadiusMeters,
                            in: 50...1000,
                            step: 50)
                    if settings.homeCoordinate == nil {
                        Text("安全降级中：你尚未设置「常住地」，系统已自动 fail-closed 降级为「仅地名」（暂不导出坐标与小区名）；设置常住地后自动恢复家附近脱敏轨迹。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section("开放导出的类别") {
                Toggle("GPS 轨迹与 GPX 文件", isOn: $bindSettings.agentPrivacy.includeRoutes)
                Toggle("排泄记录（尿尿 / 便便性状）", isOn: $bindSettings.agentPrivacy.includePottyEvents)
                Toggle("体重记录", isOn: $bindSettings.agentPrivacy.includeWeights)
                Toggle("社会化清单进度", isOn: $bindSettings.agentPrivacy.includeSocialization)
                Toggle("旅行日记", isOn: $bindSettings.agentPrivacy.includeTrips)
            }

            Section {
                if agentSync.pendingProposals.isEmpty {
                    HStack {
                        Text("暂无待确认的 Agent 写入提议")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("刷新") {
                            agentSync.refreshInbox(settings: settings, context: context)
                        }
                        .font(.caption)
                    }
                } else {
                    ForEach(agentSync.pendingProposals) { p in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("来自：\(p.proposedBy)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Spacer()
                                Text(ChineseFormat.dateTime(p.timestamp))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(proposalSummary(p))
                                .font(.subheadline)
                            HStack(spacing: 12) {
                                Button("采纳并入库") {
                                    if let err = agentSync.acceptProposal(p, context: context, settings: settings) {
                                        alertTitle = "无法采纳提案"
                                        alertMessage = err
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("忽略删除", role: .destructive) {
                                    agentSync.rejectProposal(p, settings: settings)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if !agentSync.malformedInboxFilenames.isEmpty {
                    ForEach(agentSync.malformedInboxFilenames, id: \.self) { filename in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("无法解析的收件箱文件")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text(filename)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("删除", role: .destructive) {
                                agentSync.deleteMalformedInboxFile(filename, settings: settings)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            } header: {
                Text("收件箱 inbox/（目录异步提案）")
            }
        }
        .navigationTitle("Agent 目录与 MCP")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.agentPrivacy) { _, _ in
            agentSync.scheduleSync(context: context, settings: settings)
        }
        .onChange(of: settings.agentSyncEnabled) { _, enabled in
            if enabled {
                agentSync.scheduleSync(context: context, settings: settings)
            }
        }
        .onChange(of: settings.agentUIAuthority) { _, newMode in
            if newMode == .fullAuto {
                agentSync.refreshInbox(settings: settings, context: context)
            }
        }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                do {
                    try agentSync.saveFolderSelection(url: url, settings: settings)
                    agentSync.syncNow(context: context, settings: settings)
                } catch {
                    alertTitle = "目录授权失败"
                    alertMessage = error.localizedDescription
                }
            }
        }
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .onAppear {
            agentSync.refreshInbox(settings: settings, context: context)
        }
    }

    private func proposalSummary(_ p: AgentInboxProposal) -> String {
        switch p.kind {
        case .walkEvent:
            let scoreText = p.stoolScore.map { "（性状 \($0) 分）" } ?? ""
            return "记录事件：\(p.eventType?.displayName ?? "备注")\(scoreText) \(p.text ?? "")"
        case .weight:
            return "记录体重：\(p.weightKg.map(ChineseFormat.weight) ?? "—") \(p.text ?? "")"
        case .tripNote:
            return "追加旅行日记：\(p.text ?? "")"
        case .walkNote:
            return "补充遛狗备注：\(p.text ?? "")"
        case .uiLayout:
            guard let layout = p.uiLayout else { return "界面编排提议（无详细配置）" }
            var parts: [String] = []
            let themeTitle = layout.themeTokens?.customThemeName ?? layout.theme.displayName
            parts.append("主题：\(themeTitle)")
            if let tokens = layout.themeTokens {
                var styleBits: [String] = []
                if let app = tokens.appearance { styleBits.append(app.displayName) }
                if let surf = tokens.surfaceStyle { styleBits.append(surf.displayName) }
                if let typo = tokens.typography { styleBits.append(typo.displayName) }
                if let dens = tokens.density { styleBits.append(dens.displayName) }
                if !styleBits.isEmpty {
                    parts.append("设计体系：\(styleBits.joined(separator: " · "))")
                }
            }
            if let tabs = layout.navigationTabs {
                let names = tabs.filter(\.enabled).map { $0.customTitle ?? $0.kind.defaultTitle }
                parts.append("底部 Tab：\(names.joined(separator: " / "))")
            }
            if let cards = layout.customCards, !cards.isEmpty {
                parts.append("原创自定义卡片：\(cards.count) 张（\(cards.map(\.title).joined(separator: "、"))）")
            }
            let watchPages = layout.watchLayout.effectivePageOrder.map(\.displayName).joined(separator: "→")
            parts.append("手表页面：\(watchPages)")
            if let note = p.text, !note.isEmpty {
                parts.append("说明：\(note)")
            }
            return parts.joined(separator: "\n")
        }
    }
}
