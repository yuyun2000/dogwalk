import CoreLocation
import DogWalkCore
import MapKit
import SwiftData
import SwiftUI
import UIKit

struct ActiveWalkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \SocialItemEntity.sortOrder) private var socialItems: [SocialItemEntity]

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showPoopSheet = false
    @State private var showSocialSheet = false
    @State private var showEndConfirm = false
    @State private var discardID: UUID?
    @State private var showDiscard = false
    @State private var finishNote = ""
    @State private var finishSummaryText = ""

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var isLocationDenied: Bool {
        session.activeSource == .phone &&
        (session.locationAuthStatus == .denied || session.locationAuthStatus == .restricted)
    }

    @Environment(\.dynamicTypeSize) private var textSize
    private var large: Bool { textSize >= .xxLarge }
    private var row: AnyLayout {
        large ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    var body: some View {
        NavigationStack {
            Group {
                if large {
                    ScrollView { recordingContent }
                } else {
                    recordingContent
                }
            }
            .dogWalkCanvas(palette)
            .navigationTitle("遛狗中 · \(session.activeDogName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("收起") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Text(session.recordingSourceTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .sheet(isPresented: $showPoopSheet) {
                QuickPoopSheet { score, note in
                    session.logQuickEvent(type: .poop, stoolScore: score, note: note)
                }
            }
            .sheet(isPresented: $showSocialSheet) {
                QuickSocialPickerSheet(items: socialItems) { item, reaction in
                    session.logQuickEvent(type: .social, socialItemID: item.id, reaction: reaction, note: item.title)
                }
            }
            .alert("结束并保存这次遛狗？", isPresented: $showEndConfirm) {
                TextField("备注（可选）", text: $finishNote)
                Button("保存结束") {
                    let noteText = finishNote.isEmpty ? nil : finishNote
                    Task {
                        _ = await session.finishWalk(note: noteText)
                        if !session.isRecording { dismiss() }
                    }
                }
                Button("放弃本次…", role: .destructive) {
                    discardID = session.activeWalkID
                    showDiscard = true
                }
                Button("继续遛", role: .cancel) {}
            } message: {
                Text(finishSummaryText)
            }
            .alert("确定放弃本次遛狗？", isPresented: $showDiscard) {
                Button("保留记录", role: .cancel) {}
                Button("确定放弃", role: .destructive) {
                    Task {
                        guard discardID != nil, discardID == session.activeWalkID else { return }
                        await session.discardActiveWalk()
                        if !session.isRecording { dismiss() }
                    }
                }
            } message: {
                Text("放弃后无法恢复本次轨迹和打点。")
            }
            .alert("看起来已经到家？", isPresented: Binding(
                get: { session.autoEndSuggestion != nil },
                set: { if !$0 { session.autoEndSuggestion = nil } }
            )) {
                Button("结束并保存") {
                    session.autoEndSuggestion = nil
                    Task {
                        _ = await session.finishWalk()
                        if !session.isRecording { dismiss() }
                    }
                }
                Button("继续遛狗", role: .cancel) {
                    session.autoEndSuggestion = nil
                }
            } message: {
                Text(session.autoEndSuggestion?.message ?? "")
            }
        }
    }

    private var recordingContent: some View {
        VStack(spacing: 0) {
            if let notice = session.recordingNotice {
                row {
                    Label(notice, systemImage: "info.circle")
                        .font(.footnote)
                    Spacer()
                    if session.activeSource == .watch {
                        Button("退出手机同步") {
                            Task {
                                await session.detachWatchMirror()
                                dismiss()
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.card)
            }
            if isLocationDenied {
                locationDeniedBanner
            }
            ActiveWalkLiveMapView(
                camera: $camera,
                accent: palette.accent,
                homeCoordinate: settings.homeCoordinate,
                homeLabel: settings.homeLabel
            )
            .frame(minHeight: large ? 190 : 90)
            controlsPanel
        }
    }

    private var locationDeniedBanner: some View {
        row {
            Image(systemName: "location.slash.fill")
                .foregroundStyle(.orange)
            Text("未开启定位，无法绘制轨迹。允许运动与健身后仍可计步估距。")
                .font(.caption)
                .foregroundStyle(palette.primaryText)
            Spacer()
            Button("前往设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.14))
    }

    private var controlsPanel: some View {
        let peeCount = session.activeEvents.filter { $0.type == .pee }.count
        let poopCount = session.activeEvents.filter { $0.type == .poop }.count
        let socialCount = session.activeEvents.filter { $0.type == .social }.count
        let waterCount = session.activeEvents.filter { $0.type == .note && ($0.note == "喝水" || $0.note == "中途喝水") }.count

        return VStack(spacing: 14) {
            // 独立子视图承接每秒计时刷新，避免每秒重建上方 MapKit 视图
            ActiveWalkTelemetryHeader(palette: palette)

            // 单手超大打点按钮（含喝水，与 Watch 端保持一致）
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: large ? 2 : 4), spacing: 8) {
                bigEventButton(
                    title: "尿尿",
                    count: peeCount,
                    icon: "drop.fill",
                    tint: .blue
                ) {
                    session.logQuickEvent(type: .pee)
                }

                bigEventButton(
                    title: "便便",
                    count: poopCount,
                    icon: "leaf.fill",
                    tint: .brown
                ) {
                    showPoopSheet = true
                }

                bigEventButton(
                    title: "社会化",
                    count: socialCount,
                    icon: "sparkles",
                    tint: .purple
                ) {
                    showSocialSheet = true
                }

                bigEventButton(
                    title: "喝水",
                    count: waterCount,
                    icon: "cup.and.saucer.fill",
                    tint: .cyan
                ) {
                    session.logQuickEvent(type: .note, note: "喝水")
                }
            }

            // 暂停 / 结束控制
            row {
                Button {
                    session.togglePause()
                } label: {
                    HStack {
                        Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        Text(session.isPaused ? "继续" : "暂停")
                    }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(session.isPaused ? palette.accent : palette.innerChip,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(session.isPaused ? palette.onAccent : palette.primaryText)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: session.isPaused)
                }
                .buttonStyle(WalkPressStyle())

                Button {
                    finishSummaryText = "时长 \(ChineseFormat.duration(TimeInterval(session.activeElapsedSeconds)))，距离 \(ChineseFormat.distance(session.activeDistanceMeters))。"
                    showEndConfirm = true
                } label: {
                    Label("结束保存", systemImage: "stop.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(WalkPressStyle())
            }
        }
        .padding(18)
        .background(palette.card)
        .overlay(alignment: .top) {
            Divider().overlay(palette.cardBorder)
        }
    }

    private func bigEventButton(title: String, count: Int, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.headline)
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : count)
                Text(count > 0 ? "\(title) \(count)" : title)
                    .font(.caption.weight(.semibold))
                    .walkNumber(count)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(tint)
        }
        .buttonStyle(WalkPressStyle())
        .accessibilityLabel("记录\(title)，本次已记录 \(count) 次")
    }
}

/// 隔离实时地图观察作用域：仅依赖 `activePoints` 与 `activeEvents`，不受每秒计时器刷新影响。
private struct ActiveWalkLiveMapView: View {
    @Binding var camera: MapCameraPosition
    let accent: Color
    let homeCoordinate: GeoCoordinate?
    let homeLabel: String

    @Environment(WalkSessionManager.self) private var session
    @Environment(CollarBLEManager.self) private var collar

    var body: some View {
        let parts = FootprintMap.segments(session.activePoints).map { $0.map(\.mapDisplayCoordinate) }
        let dogParts = FootprintMap.segments(session.activeDogPoints, speedLimit: 18, gapSeconds: 6)
        let stale = !collar.isConnected || (collar.lastDogFix?.timeIntervalSinceNow ?? -100) < -15
        Map(position: $camera) {
            UserAnnotation()
            if let home = homeCoordinate, home.isValid {
                Annotation(homeLabel.isEmpty ? "家" : homeLabel, coordinate: home.mapDisplayCoordinate) {
                    HomeMapPinView(compact: true)
                }
            }
            ForEach(parts.indices, id: \.self) { index in
                MapPolyline(coordinates: parts[index])
                    .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: parts[index])
                    .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            ForEach(dogParts.indices, id: \.self) { i in
                MapPolyline(coordinates: dogParts[i].map(\.mapDisplayCoordinate))
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            if let latestDog = dogParts.last?.last?.mapDisplayCoordinate {
                Annotation(session.activeDogName, coordinate: latestDog) {
                    WalkMapBadge(symbol: "pawprint.fill", tint: stale ? .gray : .orange, size: 29)
                }
            }
            ForEach(session.activeEvents) { ev in
                if let lat = ev.latitude, let lon = ev.longitude {
                    let displayCoord = GeoCoordinate(latitude: lat, longitude: lon).mapDisplayCoordinate
                    Annotation(ev.type.displayName, coordinate: displayCoord) {
                        WalkMapBadge(symbol: ev.type.systemImage, tint: ev.type.mapTint)
                    }
                }
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .onAppear {
            #if DEBUG
            if DogWalkModelContainer.isStoreDemoMode, !session.activePoints.isEmpty {
                let pts = session.activePoints.map(\.mapDisplayCoordinate)
                let minLat = pts.map(\.latitude).min() ?? 22.495
                let maxLat = pts.map(\.latitude).max() ?? 22.497
                let minLon = pts.map(\.longitude).min() ?? 113.946
                let maxLon = pts.map(\.longitude).max() ?? 113.950
                camera = .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                    span: MKCoordinateSpan(
                        latitudeDelta: max(0.006, (maxLat - minLat) * 1.9),
                        longitudeDelta: max(0.006, (maxLon - minLon) * 1.9)
                    )
                ))
                return
            }
            #endif
            if let home = homeCoordinate, home.isValid, session.latestLocation == nil {
                camera = .userLocation(fallback: .region(MKCoordinateRegion(
                    center: home.mapDisplayCoordinate,
                    latitudinalMeters: 1000,
                    longitudinalMeters: 1000
                )))
            }
        }
        .frame(maxHeight: .infinity)
    }
}

/// 隔离高频 1Hz 计时与幼犬上限提示刷新作用域。
private struct ActiveWalkTelemetryHeader: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let palette: DogWalkThemePalette
    @Environment(WalkSessionManager.self) private var session
    @Environment(CollarBLEManager.self) private var collar

    var body: some View {
        VStack(spacing: 12) {
            if let cap = session.activePuppyCapMinutes {
                capBanner(capMinutes: cap)
            }

            if let notice = session.watchAssistanceNotice {
                Label(notice, systemImage: "applewatch")
                    .font(.caption).foregroundStyle(palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if collar.isConnected || session.activeCollarSessionID != nil {
                collarTelemetryStrip
            }

            let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.isPaused ? "遛狗时长（已暂停）" : "遛狗时长")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(ChineseFormat.clockTimer(TimeInterval(session.activeElapsedSeconds)))
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.primaryText)
                        .monospacedDigit()
                }
                Spacer()
                VStack(alignment: textSize >= .xxLarge ? .leading : .trailing, spacing: 2) {
                    Text(session.estimatedDistance ? "距离 · 含计步估算" : "距离")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(ChineseFormat.distance(session.activeDistanceMeters))
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                    if let steps = session.stepCount {
                        Text("我的步数 · \(steps) 步")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    } else if session.motionDenied {
                        Text("计步未授权").font(.caption).foregroundStyle(.orange)
                    }
                    if let hr = session.activeAverageHeartRate, hr > 0 {
                        Text("心率 \(ChineseFormat.heartRate(hr))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
    }

    private func capBanner(capMinutes: Int) -> some View {
        let capStatus = ExerciseGoalEngine.evaluateSessionCap(
            activeSeconds: session.activeElapsedSeconds,
            singleWalkCapMinutes: capMinutes
        )
        let ratio = min(1.0, Double(session.activeElapsedSeconds) / Double(max(1, capMinutes * 60)))
        let barColor: Color
        let labelText: String
        switch capStatus {
        case .normal:
            barColor = palette.accent
            labelText = "幼犬单次建议上限：\(capMinutes) 分钟"
        case .approaching(let rem):
            barColor = .orange
            labelText = "即将到达幼犬上限（剩余约 \(max(1, rem / 60)) 分钟）"
        case .exceeded:
            barColor = .red
            labelText = "已超出幼犬建议上限（\(capMinutes) 分钟），建议返程休息"
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text(labelText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(barColor)
            ProgressView(value: ratio)
                .tint(barColor)
        }
    }

    private var collarTelemetryStrip: some View {
        let status = collar.liveStatus
        let recording = collar.isConnected && status?.mode == .walking &&
            status?.sessionId == session.activeCollarSessionID
        let dogDist = session.activeDogDistanceMeters
        let sprints = recording ? Int(status?.sprintCount ?? 0) : 0
        let battery = collar.batteryPct
        let statusPrefix: String = {
            if !collar.isConnected { return "项圈未连接" }
            if status?.mode == .savePending { return "待保存，请勿断电" }
            if recording && session.isPaused { return "主人已暂停 · 项圈仍在采集" }
            if recording, let status {
                return status.recordingLabel(expected: session.activeCollarSessionID, diagnostic: collar.gpsDiagnostic)
            }
            return session.activeCollarSessionID == nil ? "项圈已连" : "等待项圈确认"
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(recording ? Color.orange : Color.gray)
                .frame(width: 7, height: 7)
            Image(systemName: "pawprint.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusPrefix)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                if let fix = collar.lastDogFix, !recording || fix.timeIntervalSinceNow < -15 {
                    Text("项圈上次定位 \(ChineseFormat.timeOnly(fix))").font(.caption2).foregroundStyle(.secondary)
                }
                if recording || dogDist > 0 {
                    Text(collarSummaryText(dogDist: dogDist, steps: recording ? collar.liveDogSteps : nil,
                                           sprints: sprints, battery: battery))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if collar.supportsFind {
                Button {
                    collar.beepCollar(seconds: 3)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("让项圈蜂鸣寻狗")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
        )
    }

    private func collarSummaryText(dogDist: Double, steps: Int?, sprints: Int, battery: Int?) -> String {
        var parts = ["狗狗约 \(ChineseFormat.distance(dogDist))"]
        if let steps { parts.append("约 \(steps) 步") }
        if sprints > 0 { parts.append("冲刺 \(sprints) 次") }
        if let battery {
            parts.append("电量约 \(battery)%")
        }
        return parts.joined(separator: " · ")
    }
}

struct QuickSocialPickerSheet: View {
    let items: [SocialItemEntity]
    let onPick: (SocialItemEntity, SocialReaction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reaction: SocialReaction = .pending
    @State private var searchText = ""

    private var filtered: [SocialItemEntity] {
        if searchText.isEmpty { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(searchText) || $0.category.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("狗狗反应", selection: $reaction) {
                    ForEach(SocialReaction.allCases) { r in
                        Text(r.displayName).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top)
                Text("点下方项目即可记录，反应可以回家后再选。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)

                DogWalkList(embedded: true) {
                    ForEach(filtered) { item in
                        Button {
                            onPick(item, reaction)
                            dismiss()
                        } label: {
                            HStack {
                                Text(item.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(item.category)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .searchable(text: $searchText, prompt: "搜索遇到的场景或对象")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dogWalkPage()
            .navigationTitle("记录社会化接触")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
