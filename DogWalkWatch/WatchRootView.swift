import DogWalkCore
import SwiftUI

struct WatchRootView: View {
    @Environment(WatchWorkoutManager.self) private var manager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @State private var activePage = 1
    @State private var showSocialSheet = false
    @State private var showStoolSheet = false
    @State private var showDiscard = false
    @State private var showEndConfirmSheet = false
    @State private var showStatusDetails = false

    private var themeAccent: Color {
        if let hex = manager.watchLayout.accentHex, let c = watchColor(hex: hex) {
            return c
        }
        return Color(red: 1.0, green: 0.42, blue: 0.17)
    }

    private var themeBackground: Color? {
        guard let hex = manager.watchLayout.backgroundHex else { return nil }
        return watchColor(hex: hex, background: true)
    }

    var body: some View {
        Group {
            if manager.legacyAssistance {
                VStack {
                    Text("正在辅助定位")
                    Text("更新 iPhone 端后可在手表操作").font(.caption)
                    Button("停止辅助") { manager.declinePhoneAssistance() }
                }
            } else if manager.needsSaveRetry {
                ScrollView {
                    VStack(spacing: 8) {
                        Label("记录尚未保存", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("采集已停止。请腾出空间后重试。").font(.footnote)
                        Button("重试保存") { Task { await manager.endWalk() } }
                            .buttonStyle(.borderedProminent).disabled(manager.saving)
                        if manager.collar.needsRetry { collarStatus }
                    }
                }
            } else if manager.showingWalk {
                activeSessionView
            } else if manager.awaitingPhoneLease {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在同步手机遛狗…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("返回") { manager.cancelAwaitingPhoneLease() }
                        .buttonStyle(.bordered)
                }
            } else {
                idleHomeView
            }
        }
        .background {
            if let bg = themeBackground {
                bg.ignoresSafeArea()
            }
        }
        .onAppear {
            #if DEBUG
            if let flag = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--store-demo-watch=") }) {
                let mode = String(flag.dropFirst("--store-demo-watch=".count))
                let page: WatchPageKind? = mode == "active" ? .quickLog : WatchPageKind(rawValue: mode)
                if let page, let index = manager.watchLayout.effectivePageOrder.firstIndex(of: page) {
                    activePage = index
                    #if targetEnvironment(simulator)
                    showEndConfirmSheet = ProcessInfo.processInfo.arguments.contains("--demo-watch-end")
                    #endif
                    showStatusDetails = page == .status && ProcessInfo.processInfo.arguments.contains("--demo-watch-details")
                }
            }
            #endif
        }
        .onChange(of: manager.displayedWalkID) { _, id in
            showDiscard = false
            showEndConfirmSheet = false
            showStoolSheet = false
            showSocialSheet = false
            if id != nil {
                let maxIdx = max(0, manager.watchLayout.effectivePageOrder.count - 1)
                activePage = min(manager.watchLayout.defaultActivePage, maxIdx)
            } else {
                showStatusDetails = false
            }
        }
        .sheet(isPresented: $showStatusDetails) {
            statusDetails
        }
        .sheet(isPresented: $showSocialSheet) {
            List(manager.watchLayout.quickSocialTitles, id: \.self) { title in
                Button(title) {
                    manager.logEvent(type: .social, socialTitle: title)
                    showSocialSheet = false
                }
            }
            .navigationTitle("社会化打点")
        }
        .sheet(isPresented: $showStoolSheet) {
            List {
                Button("直接记录（不评分）") {
                    manager.logEvent(type: .poop)
                    showStoolSheet = false
                }
                ForEach(StoolScoreInfo.all, id: \.score) { info in
                    Button(info.label) {
                        manager.logEvent(type: .poop, stoolScore: info.score)
                        showStoolSheet = false
                    }
                }
            }
            .navigationTitle("便便性状")
        }
        .sheet(isPresented: $showEndConfirmSheet) {
            ScrollView {
                endOptions
            }
            .alert("确定放弃本次遛狗？", isPresented: $showDiscard) {
                Button("保留记录", role: .cancel) {}
                Button("确定放弃", role: .destructive) {
                    showEndConfirmSheet = false
                    Task { await manager.discardWalk() }
                }
            } message: {
                Text("放弃后无法恢复本次轨迹和打点。")
            }
        }
        .alert("似乎已经到家？", isPresented: Binding(
            get: { manager.autoEndSuggestion != nil },
            set: { if !$0 { manager.autoEndSuggestion = nil } }
        )) {
            Button("结束并保存") {
                manager.autoEndSuggestion = nil
                Task { await manager.endWalk() }
            }
            Button("继续遛", role: .cancel) { manager.autoEndSuggestion = nil }
        } message: {
            Text(manager.autoEndSuggestion?.message ?? "")
        }
    }

    private var endOptions: some View {
        VStack(spacing: 8) {
            Text("结束并保存本次遛狗？")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("\(ChineseFormat.duration(TimeInterval(manager.elapsedSeconds))) · \(ChineseFormat.distance(manager.distanceMeters))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("确认结束保存") {
                showEndConfirmSheet = false
                Task { await manager.endWalk() }
            }
            .buttonStyle(.borderedProminent)
            .tint(themeAccent)

            Button("返回遛狗") {
                showEndConfirmSheet = false
            }
            .buttonStyle(.bordered)
            if !manager.assistingPhone {
                Button("放弃本次…", role: .destructive) { showDiscard = true }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 6)
    }

    // MARK: - 待机首页（支持 Agent 自定义主题色、大标题与贴士）

    @ViewBuilder private var collarStatus: some View {
        if let message = manager.collar.message {
            Button(message) { manager.collar.retry() }
                .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                .buttonStyle(.plain)
                .foregroundStyle(manager.collar.needsRetry ? Color.orange : themeAccent)
                .allowsHitTesting(manager.collar.needsRetry)
        }
    }

    private var idleHomeView: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "pawprint.fill")
                        .foregroundStyle(themeAccent)
                    Text(manager.watchLayout.idleHeadline ?? manager.selectedDog.name)
                        .font(.headline)
                        .lineLimit(1)
                    if manager.dogs.count > 1 {
                        Button {
                            manager.cycleSelectedDog()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("切换狗狗")
                    }
                }

                if manager.collar.message != nil {
                    collarStatus
                } else if manager.watchLayout.showIdleTip != false {
                    if let tip = manager.watchLayout.idleTipText, !tip.isEmpty {
                        Text(tip)
                            .font(.caption2)
                            .foregroundStyle(themeAccent)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    } else if manager.selectedDog.puppyCapMinutes > 0 {
                        Text("幼犬上限 \(manager.selectedDog.puppyCapMinutes) 分钟")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    let maxIdx = max(0, manager.watchLayout.effectivePageOrder.count - 1)
                    activePage = min(manager.watchLayout.defaultActivePage, maxIdx)
                    Task { await manager.startWalk() }
                } label: {
                    Label("开始遛狗", systemImage: "figure.walk")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(themeAccent)

                if manager.pendingTransferCount > 0 {
                    Button {
                        manager.flushPendingTransfers(force: true)
                    } label: {
                        Text("待手机确认：\(manager.pendingTransferCount) 条")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                } else if let toast = manager.statusToast {
                    Text(toast)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .navigationTitle("带狗去")
        }
    }

    // MARK: - 遛狗中动态页面编排（支持 Agent 自由排列 controls / quickLog / status）

    private var activeSessionView: some View {
        let pages = manager.watchLayout.effectivePageOrder
        return VStack(spacing: 1) {
            TabView(selection: $activePage) {
                ForEach(Array(pages.enumerated()), id: \.offset) { idx, pageKind in
                    renderPage(pageKind)
                        .tag(idx)
                }
            }
            .tabViewStyle(.page)

            if manager.collar.needsRetry && pages.indices.contains(activePage) && pages[activePage] != .controls {
                collarStatus
            }
            if let toast = manager.statusToast, !isLuminanceReduced {
                Text(toast)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .padding(.top, 2)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func renderPage(_ kind: WatchPageKind) -> some View {
        switch kind {
        case .controls:
            controlsPage
        case .quickLog:
            quickLogPage
        case .status:
            statusPage
        }
    }

    private var displayedTimerText: String {
        if isLuminanceReduced {
            let mins = manager.elapsedSeconds / 60
            return String(format: "%02d:--", mins)
        }
        return ChineseFormat.clockTimer(TimeInterval(manager.elapsedSeconds))
    }

    private var controlsPage: some View {
        let metrics = manager.watchLayout.primaryMetrics
        let compact = manager.watchLayout.compactMetrics == true
        return VStack(spacing: compact ? 5 : 8) {
            if metrics.contains(.duration) || metrics.isEmpty {
                Text(displayedTimerText)
                    .font(.system(size: compact ? 26 : 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(manager.hasAlertedPuppyCap ? .red : .primary)
            }

            HStack(spacing: 8) {
                if metrics.contains(.distance) {
                    Text((manager.estimatedDistance ? "≈" : "") + ChineseFormat.distance(manager.distanceMeters))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let steps = manager.stepCount {
                    Text("\(steps) 步").font(.caption2.monospacedDigit())
                }
                if metrics.contains(.heartRate), manager.heartRateBPM > 0 {
                    Label("\(Int(manager.heartRateBPM))", systemImage: "heart.fill")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.pink)
                }
            }

            if manager.isPaused && manager.collar.confirmedRecording && !manager.assistingPhone {
                Text("主人暂停 · 项圈仍采集").font(.caption2).foregroundStyle(.orange)
            } else if !manager.assistingPhone, manager.collar.message != nil {
                collarStatus
            } else if manager.assistingPhone {
                Text(manager.isPhoneReachable ? (manager.isPaused ? "iPhone 已暂停" : "iPhone 记录中") : "等待 iPhone").font(.caption2).foregroundStyle(.secondary)
            } else if metrics.contains(.puppyCap), manager.selectedDog.puppyCapMinutes > 0 {
                let ratio = min(1.0, Double(manager.elapsedSeconds) / Double(manager.selectedDog.puppyCapMinutes * 60))
                ProgressView(value: ratio)
                    .tint(manager.hasAlertedPuppyCap ? .red : themeAccent)
            }

            HStack(spacing: 8) {
                Button {
                    manager.togglePause()
                } label: {
                    Image(systemName: manager.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(manager.isPaused ? "继续遛狗" : "暂停遛狗")

                Button(role: .destructive) {
                    showEndConfirmSheet = true
                } label: {
                    Image(systemName: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityLabel("结束遛狗")
            }
        }
        .padding(.horizontal, 6)
    }

    private var quickLogPage: some View {
        let buttons = manager.watchLayout.quickButtons
        let topTwo = Array(buttons.prefix(2))
        let rest = Array(buttons.dropFirst(2))

        return VStack(spacing: 7) {
            HStack {
                Text(displayedTimerText)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(themeAccent)
                Spacer()
                Text((manager.estimatedDistance ? "≈" : "") + ChineseFormat.distance(manager.distanceMeters))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 7) {
                ForEach(topTwo) { kind in
                    watchBigButton(kind)
                }
            }
            .frame(height: rest.count >= 2 ? 64 : 74)

            if !rest.isEmpty {
                HStack(spacing: 6) {
                    ForEach(rest) { kind in
                        watchCompactButton(kind)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func watchBigButton(_ kind: WatchQuickButtonKind) -> some View {
        let baseLabel = manager.watchLayout.label(for: kind)
        switch kind {
        case .pee:
            Button { manager.logEvent(type: .pee) } label: {
                VStack(spacing: 4) {
                    Image(systemName: "drop.fill").font(.title3)
                    let c = manager.events.filter { $0.type == .pee }.count
                    Text(c > 0 ? "\(baseLabel) \(c)" : baseLabel).font(.caption.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        case .poop:
            Button { showStoolSheet = true } label: {
                VStack(spacing: 4) {
                    Image(systemName: "leaf.fill").font(.title3)
                    let c = manager.events.filter { $0.type == .poop }.count
                    Text(c > 0 ? "\(baseLabel) \(c)" : baseLabel).font(.caption.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.brown)
        case .social:
            Button { showSocialSheet = true } label: {
                VStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.title3)
                    Text(baseLabel).font(.caption.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
        case .water:
            Button { manager.logEvent(type: .note, note: "中途喝水") } label: {
                VStack(spacing: 4) {
                    Image(systemName: "cup.and.saucer.fill").font(.title3)
                    Text(baseLabel).font(.caption.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
        }
    }

    @ViewBuilder
    private func watchCompactButton(_ kind: WatchQuickButtonKind) -> some View {
        let baseLabel = manager.watchLayout.label(for: kind)
        switch kind {
        case .pee:
            Button { manager.logEvent(type: .pee) } label: {
                Label(baseLabel, systemImage: "drop.fill").font(.caption2).lineLimit(1).frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).tint(.blue)
        case .poop:
            Button { showStoolSheet = true } label: {
                Label(baseLabel, systemImage: "leaf.fill").font(.caption2).lineLimit(1).frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).tint(.brown)
        case .social:
            Button { showSocialSheet = true } label: {
                Label(baseLabel, systemImage: "sparkles").font(.caption2).lineLimit(1).frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).tint(.purple)
        case .water:
            Button { manager.logEvent(type: .note, note: "中途喝水") } label: {
                Label(baseLabel, systemImage: "cup.and.saucer.fill").font(.caption2).lineLimit(1).frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).tint(.teal)
        }
    }

    private var statusPage: some View {
        ViewThatFits(in: .vertical) {
            statusDashboard.fixedSize(horizontal: false, vertical: true)
            ScrollView { statusDashboard }
        }
        .padding(.horizontal, 4)
    }

    private var statusDashboard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "pawprint.fill")
                    .foregroundStyle(themeAccent)
                    .accessibilityHidden(true)
                Text(manager.selectedDog.name)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if manager.isPaused {
                    Image(systemName: "pause.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("已暂停")
                }
            }
            .font(.headline)

            let heartRate = manager.heartRateBPM > 0 ? Int(manager.heartRateBPM) : nil
            HStack(spacing: 4) {
                statusMetric("我的心率", symbol: "heart.fill", color: .pink,
                             value: heartRate.map { "\($0)" } ?? "—",
                             spokenValue: heartRate.map { "每分钟 \($0) 次" } ?? "暂无读数")
                statusMetric(manager.sportRecording ? "运动模式" : "轨迹点", symbol: "location.fill", color: .mint,
                             value: "\(manager.routePointCount)", spokenValue: "\(manager.routePointCount) 个")
            }

            Button {
                showStatusDetails = true
            } label: {
                HStack(spacing: 6) {
                    if manager.pendingTransferCount > 0 {
                        Image(systemName: "arrow.up.circle.fill").foregroundStyle(.orange)
                    } else if manager.isPhoneReachable {
                        Image(systemName: "iphone").foregroundStyle(.green)
                    } else {
                        Image(systemName: "applewatch").foregroundStyle(themeAccent)
                    }
                    Text(connectionSummary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.primary.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(connectionSummary)
            .accessibilityHint("查看手机连接、待传记录和健康写入设置")
        }
    }

    private func statusMetric(_ title: String, symbol: String, color: Color, value: String, spokenValue: String) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(color)
                Text(value)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .monospacedDigit()
            }
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
    }

    // 手机能响应即时消息，并不代表某条记录已经传送成功。
    private var connectionSummary: String {
        if manager.assistingPhone { return manager.isPhoneReachable ? "iPhone 主记录" : "等待 iPhone" }
        if manager.pendingTransferCount > 0 { return "待确认 \(manager.pendingTransferCount) 条" }
        return manager.isPhoneReachable ? "iPhone 已连接" : "手表记录"
    }

    private var statusDetails: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text(connectionSummary)
                    .font(.headline)
                Text(manager.assistingPhone ? (manager.isPhoneReachable ? "手表打点、暂停和结束会同步到手机，由手机保存本次遛狗。" : "暂时联系不上 iPhone，请在手机上确认记录和操作。") : manager.isPhoneReachable
                     ? "保存本次遛狗后，手表会自动发送记录。"
                     : "暂时联系不上 iPhone。保存后手表会自动尝试发送。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if manager.pendingTransferCount > 0 {
                    Button("待确认 \(manager.pendingTransferCount) 条 · 重试") {
                        manager.flushPendingTransfers(force: true)
                    }
                    .tint(.orange)
                }
                Divider()
                if let steps = manager.stepCount {
                    Text("我的步数 · \(steps) 步")
                }
                if manager.estimatedDistance { Text("含计步估距").font(.caption2) }
                if manager.assistingPhone {
                    Button("退出联动") {
                        showStatusDetails = false
                        manager.declinePhoneAssistance()
                    }
                }
                Text("健康写入设置")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(manager.workoutWriteMode.shortName)
                    .font(.caption.weight(.semibold))
                Button("完成") { showStatusDetails = false }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 4)
        }
    }

    private func watchColor(hex: String, background: Bool = false) -> Color? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        // watchOS 使用浅色前景。按相对亮度压暗过亮的底色、提亮过暗的强调色，仅调整显示。
        func linear(_ channel: UInt64) -> Double {
            let c = Double(channel & 0xFF) / 255.0
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linear(value >> 16), g = linear(value >> 8), b = linear(value)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let shade = background && luminance > 0.03 ? 0.03 / luminance : 1
        let lift = !background && luminance < 0.20 ? (0.20 - luminance) / (1 - luminance) : 0
        func adjusted(_ channel: Double) -> Double { channel * shade + (1 - channel) * lift }
        return Color(.sRGBLinear, red: adjusted(r), green: adjusted(g), blue: adjusted(b))
    }
}
