import DogWalkCore
import MapKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 惰性导出 Transferable（仅用户点击分享时才写磁盘，body 零 I/O）

private struct WalkPackageTransferFile: Transferable, Sendable {
    let walkID: UUID

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(exportedAs: "com.yunxuanwu.dogwalk.package")) { item in
            let url = try await MainActor.run { () throws -> URL in
                let context = DogWalkModelContainer.shared.mainContext
                let walks = try context.fetch(FetchDescriptor<WalkEntity>())
                guard let walk = walks.first(where: { $0.id == item.walkID }) else {
                    throw NSError(domain: "DogWalkExport", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该次遛狗记录"])
                }
                let events = try context.fetch(FetchDescriptor<WalkEventEntity>()).filter { $0.walkID == walk.id }
                let dogs = try context.fetch(FetchDescriptor<DogEntity>()).filter { walk.dogIDs.contains($0.id) }.map { $0.toDTO() }
                return try TransferImportExportService.exportSingleWalkPackage(walk, events: events, dogDTOs: dogs, context: context)
            }
            return SentTransferredFile(url)
        }
    }
}

private struct WalkGPXTransferFile: Transferable, Sendable {
    let walkID: UUID

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(importedAs: "com.topografix.gpx")) { item in
            let url = try await MainActor.run { () throws -> URL in
                let context = DogWalkModelContainer.shared.mainContext
                let walks = try context.fetch(FetchDescriptor<WalkEntity>())
                guard let walk = walks.first(where: { $0.id == item.walkID }) else {
                    throw NSError(domain: "DogWalkExport", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该次遛狗记录"])
                }
                let events = try context.fetch(FetchDescriptor<WalkEventEntity>()).filter { $0.walkID == walk.id }
                return try TransferImportExportService.exportSingleWalkGPX(walk, events: events)
            }
            return SentTransferredFile(url)
        }
    }
}

extension WalkEntity {
    func participantNames(in dogs: [DogEntity]) -> String {
        guard !dogIDs.isEmpty else { return "未指定" }
        var names = dogs.filter { dogIDs.contains($0.id) }.map(\.name)
        if names.count < dogIDs.count { names.append("历史档案") }
        return names.joined(separator: "、")
    }
}

struct WalkDetailView: View {
    @Bindable var walk: WalkEntity

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]
    @Query(sort: \WalkEventEntity.timestamp) private var allEvents: [WalkEventEntity]
    @Query(sort: \TripEntity.startDate, order: .reverse) private var trips: [TripEntity]
    @Query private var localHealthLinks: [LocalHealthLinkEntity]
    @Query(sort: \MediaPhotoEntity.sortOrder) private var allMediaPhotos: [MediaPhotoEntity]

    private enum TrackDisplayMode: String, CaseIterable, Identifiable {
        case both = "双轨对比"
        case ownerOnly = "仅看主人"
        case dogOnly = "仅看狗狗"

        var id: String { rawValue }
    }

    @State private var camera: MapCameraPosition = .automatic
    @State private var cachedRouteCoords: [CLLocationCoordinate2D] = []
    @State private var ownerSegments: [[CLLocationCoordinate2D]] = []
    @State private var dogSegments: [[CLLocationCoordinate2D]] = []
    @State private var cachedDogRouteCoords: [CLLocationCoordinate2D] = []
    @State private var trackDisplayMode: TrackDisplayMode = .both
    @State private var showEditSheet = false
    @State private var showAddPoopSheet = false
    @State private var showDeleteConfirm = false
    @State private var showShareCardSheet = false
    @State private var pickedWalkPhotos: [PhotosPickerItem] = []
    @State private var isLoadingPhotos = false
    @State private var photoToDelete: MediaPhotoEntity?
    @State private var eventToDelete: WalkEventEntity?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var walkEvents: [WalkEventEntity] {
        allEvents.filter { $0.walkID == walk.id }
    }

    private var walkPhotos: [MediaPhotoEntity] {
        allMediaPhotos.filter { $0.ownerKind == MediaPhotoEntity.walkOwnerKind && $0.ownerID == walk.id }
    }

    private var hasDualTrackData: Bool {
        !cachedDogRouteCoords.isEmpty || walk.hasDogRoute
    }

    private var hasCollarStats: Bool {
        walk.hasDogRoute || walk.dogActivity != nil || (walk.dogDistanceMeters ?? 0) > 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                mapCard
                metricsGrid
                if hasCollarStats {
                    dogCollarActivityCard
                }
                walkPhotosCard
                eventsCard
                metadataCard
                exportSection
            }
            .padding(16)
        }
        .dogWalkCanvas(palette)
        .navigationTitle(walk.placeName ?? "遛狗详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showShareCardSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("生成散步分享卡片")
                Button("编辑") { showEditSheet = true }
            }
        }
        .task(id: walk.updatedAt) {
            ownerSegments = FootprintMap.segments(walk.routePoints, speedLimit: 5).map { $0.map(\.mapDisplayCoordinate) }
            let ownerCoords = ownerSegments.flatMap { $0 }
            dogSegments = FootprintMap.segments(walk.dogRoutePoints, speedLimit: 18).map { $0.map(\.mapDisplayCoordinate) }
            let dogCoords = dogSegments.flatMap { $0 }
            cachedRouteCoords = ownerCoords
            cachedDogRouteCoords = dogCoords
            if ownerCoords.isEmpty && !dogCoords.isEmpty {
                trackDisplayMode = .dogOnly
            }
            let combined = ownerCoords + dogCoords
            if combined.count > 1 {
                camera = .region(regionFor(coords: combined))
            } else if let single = combined.first {
                camera = .region(MKCoordinateRegion(
                    center: single,
                    latitudinalMeters: 400,
                    longitudinalMeters: 400
                ))
            }
        }
        .sheet(isPresented: $showShareCardSheet) {
            WalkShareCardSheet(walk: walk, events: walkEvents, dogs: dogs)
        }
        .onChange(of: pickedWalkPhotos) { _, items in
            guard !items.isEmpty else { return }
            isLoadingPhotos = true
            Task {
                defer {
                    pickedWalkPhotos = []
                    isLoadingPhotos = false
                }
                var added = false
                var nextSortOrder = (walkPhotos.map(\.sortOrder).max() ?? -1) + 1
                for item in items {
                    if let raw = try? await item.loadTransferable(type: Data.self) {
                        let jpeg = await Task.detached(priority: .userInitiated) {
                            ImageDownsampler.downsampleJPEG(data: raw, maxPixelSize: 1600, quality: 0.78)
                        }.value
                        if let jpeg {
                            context.insert(MediaPhotoEntity(
                                ownerKind: MediaPhotoEntity.walkOwnerKind,
                                ownerID: walk.id,
                                sortOrder: nextSortOrder,
                                assetID: item.itemIdentifier,
                                imageData: jpeg
                            ))
                            if let assetID = item.itemIdentifier, !walk.photoAssetIDs.contains(assetID) {
                                walk.photoAssetIDs.append(assetID)
                            }
                            nextSortOrder += 1
                            added = true
                        }
                    }
                }
                if added {
                    walk.photoCount = MediaPhotoStore.photos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context).count
                    walk.updatedAt = .now
                    _ = PersistenceHelper.save(context)
                    session.afterDataChanged(context: context)
                }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            WalkEditSheet(walk: walk, dogs: dogs, walkers: walkers, trips: trips)
        }
        .sheet(isPresented: $showAddPoopSheet) {
            QuickPoopSheet { score, note in
                let center = walk.geoBounds?.center
                context.insert(WalkEventEntity(
                    walkID: walk.id,
                    type: .poop,
                    timestamp: walk.startDate.addingTimeInterval(Double(walk.activeSeconds) / 2),
                    latitude: center?.latitude,
                    longitude: center?.longitude,
                    stoolScore: score,
                    dogID: walk.dogIDs.first(where: { id in dogs.contains(where: { $0.id == id }) }) ?? walk.dogIDs.first,
                    note: note
                ))
                walk.updatedAt = .now
                _ = PersistenceHelper.save(context)
                session.afterDataChanged(context: context)
            }
        }
        .confirmationDialog("删除这次遛狗记录？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                deleteWalkAndRelations()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除本 App 内的记录、关联事件与社会化打卡；若此前同步过 Apple 健康，健康 App 里的副本不会被删除。")
        }
        .confirmationDialog(
            "移除这张沿途照片？",
            isPresented: Binding(
                get: { photoToDelete != nil },
                set: { if !$0 { photoToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移除照片", role: .destructive) {
                if let photo = photoToDelete {
                    if let assetID = photo.assetID {
                        walk.photoAssetIDs.removeAll { $0 == assetID }
                    }
                    context.delete(photo)
                    walk.photoCount = max(0, walkPhotos.count - 1)
                    walk.updatedAt = .now
                    _ = PersistenceHelper.save(context)
                    session.afterDataChanged(context: context)
                    photoToDelete = nil
                }
            }
            Button("取消", role: .cancel) { photoToDelete = nil }
        }
        .confirmationDialog(
            "删除这条沿途事件？",
            isPresented: Binding(
                get: { eventToDelete != nil },
                set: { if !$0 { eventToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除事件", role: .destructive) {
                if let ev = eventToDelete {
                    deleteEventAndMatchingExposure(ev)
                    eventToDelete = nil
                }
            }
            Button("取消", role: .cancel) { eventToDelete = nil }
        }
    }

    private func deleteWalkAndRelations() {
        for trip in trips where trip.walkIDs.contains(walk.id) {
            trip.walkIDs.removeAll { $0 == walk.id }
            trip.updatedAt = .now
        }
        if let exposures = try? context.fetch(FetchDescriptor<SocialExposureEntity>()) {
            for exp in exposures where exp.walkID == walk.id {
                context.delete(exp)
            }
        }
        for ev in walkEvents {
            context.delete(ev)
        }
        MediaPhotoStore.deletePhotos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context)
        LocalHealthBoundary.deleteLink(for: walk.id, in: context)
        context.delete(walk)
        _ = PersistenceHelper.save(context)
        session.afterDataChanged(context: context)
        dismiss()
    }

    private func deleteEventAndMatchingExposure(_ ev: WalkEventEntity) {
        if ev.type == .social,
           let exposures = try? context.fetch(FetchDescriptor<SocialExposureEntity>()),
           let linked = SocialHistory.linkedExposure(for: ev, among: exposures) {
            context.delete(linked)
        }
        context.delete(ev)
        walk.updatedAt = .now
        _ = PersistenceHelper.save(context)
        session.afterDataChanged(context: context)
    }

    private var mapCard: some View {
        let showOwner = !cachedRouteCoords.isEmpty && (trackDisplayMode == .both || trackDisplayMode == .ownerOnly || !hasDualTrackData)
        let showDog = !cachedDogRouteCoords.isEmpty && (trackDisplayMode == .both || trackDisplayMode == .dogOnly)

        return VStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                Map(position: $camera) {
                    if showOwner, cachedRouteCoords.count > 1 {
                        ForEach(ownerSegments.indices, id: \.self) { index in
                            MapPolyline(coordinates: ownerSegments[index])
                                .stroke(palette.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        }
                        if let first = cachedRouteCoords.first {
                            Annotation("起点", coordinate: first) {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 14, height: 14)
                                    .overlay(Circle().fill(palette.accent).frame(width: 8, height: 8))
                            }
                        }
                        if let last = cachedRouteCoords.last {
                            Annotation("主人终点", coordinate: last) {
                                Image(systemName: "figure.walk")
                                    .font(.caption2.bold())
                                    .foregroundStyle(palette.onAccent)
                                    .padding(5)
                                    .background(palette.accent, in: Circle())
                            }
                        }
                    }

                    if showDog, cachedDogRouteCoords.count > 1 {
                        ForEach(dogSegments.indices, id: \.self) { index in
                            MapPolyline(coordinates: dogSegments[index])
                                .stroke(Color.orange, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        }
                        if !showOwner, let firstDog = cachedDogRouteCoords.first {
                            Annotation("狗狗起点", coordinate: firstDog) {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 14, height: 14)
                                    .overlay(Circle().fill(Color.orange).frame(width: 8, height: 8))
                            }
                        }
                        if let lastDog = cachedDogRouteCoords.last {
                            Annotation("狗狗终点", coordinate: lastDog) {
                                Image(systemName: "pawprint.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.white)
                                    .padding(5)
                                    .background(Color.orange, in: Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                            }
                        }
                    }

                    ForEach(walkEvents) { ev in
                        if let lat = ev.latitude, let lon = ev.longitude {
                            Annotation(ev.type.displayName, coordinate: GeoCoordinate(latitude: lat, longitude: lon).mapDisplayCoordinate) {
                                Image(systemName: ev.type.systemImage)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(5)
                                    .background(ev.type == .pee ? Color.blue : (ev.type == .poop ? Color.brown : Color.purple), in: Circle())
                            }
                        }
                    }
                }
                .mapStyle(.standard(elevation: .realistic))

                if hasDualTrackData {
                    HStack(spacing: 10) {
                        if !cachedRouteCoords.isEmpty {
                            HStack(spacing: 4) {
                                Circle().fill(palette.accent).frame(width: 8, height: 8)
                                Text("主人").font(.caption2.weight(.semibold))
                            }
                        }
                        HStack(spacing: 4) {
                            Circle().fill(Color.orange).frame(width: 8, height: 8)
                            Text("狗狗").font(.caption2.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
                }

                if cachedRouteCoords.isEmpty && cachedDogRouteCoords.isEmpty {
                    Text(localHealthLinks.first { $0.walkID == walk.id }?.estimatedDistance == true ? "定位点不足，已按步行数据估算距离" : "本次记录未包含 GPS 轨迹")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 270)
            .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))

            if hasDualTrackData && !cachedRouteCoords.isEmpty {
                Picker("轨迹显示模式", selection: $trackDisplayMode) {
                    ForEach(TrackDisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private var dogCollarActivityCard: some View {
        let activity = walk.dogActivity
        let dogDist = activity?.fusedDistanceMeters ?? walk.dogDistanceMeters ?? GeoMath.totalDistanceMeters(points: walk.dogRoutePoints)
        let ownerDist = walk.source == .collar ? 0 : walk.distanceMeters
        let ratioText: String? = {
            guard ownerDist >= 50, dogDist > 0 else { return nil }
            return String(format: "主人的 %.1f 倍", locale: ChineseFormat.posixLocale, dogDist / ownerDist)
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "pawprint.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.orange.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("狗狗运动（项圈）")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let deviceName = activity?.collarDeviceName, !deviceName.isEmpty {
                    Text(deviceName.replacingOccurrences(of: CollarProtocol.deviceNamePrefix, with: ""))
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(palette.innerChip, in: Capsule())
                        .foregroundStyle(palette.secondaryText)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ChineseFormat.distance(dogDist))
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.orange)
                if let ratioText {
                    Text("· \(ratioText)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                }
                Spacer()
            }

            if let activity {
                if let steps = activity.estimatedSteps {
                    Label("估计 \(steps) 步", systemImage: "pawprint.fill")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                }
                if let high = activity.highIntensitySeconds {
                    Text("较强活动 \(high) 秒 · 剧烈晃动 \(activity.shakeSeconds ?? 0) 秒")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }
                if let count = activity.inferredSeconds, count > 0 {
                    Text("含 \(count) 秒短时推算轨迹").font(.caption)
                }
                if let count = activity.leashCorrections, count > 0 {
                    Text("已按牵绳长度修正 \(count) 个定位点").font(.caption)
                }
                if activity.includesStepDistance == true {
                    Text("狗狗里程含按步估算")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if activity.motionOnly == true {
                    Text("本次没有有效 GPS 定位，距离根据步数和步幅估算。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                HStack(spacing: 10) {
                    collarMiniMetric(title: "冲刺爆发", value: "\(activity.sprintCount) 次", icon: "flame.fill", tint: .red)
                    collarMiniMetric(
                        title: "最高时速",
                        value: String(format: "%.1f km/h", locale: ChineseFormat.posixLocale, activity.maxSpeedKmh),
                        icon: "gauge.with.needle.fill",
                        tint: .orange
                    )
                }

                if activity.totalActivitySeconds > 0 {
                    activityBreakdownBar(activity)
                }
            }
        }
        .warmCard(palette, padding: 14)
    }

    private func collarMiniMetric(title: String, value: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                Text(value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.primaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.innerChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func activityBreakdownBar(_ activity: DogCollarActivityMetrics) -> some View {
        let total = Double(max(1, activity.totalActivitySeconds))
        var segments: [(label: String, seconds: Int, color: Color)] = [
            ("静止", max(0, activity.restSeconds), Color.gray.opacity(0.45)),
            ("嗅闻慢走", max(0, activity.walkSeconds), Color.teal),
            ("小跑", max(0, activity.trotSeconds), Color.orange),
            ("冲刺", max(0, activity.sprintSeconds), Color.red)
        ]
        if let seconds = activity.shakeSeconds, seconds > 0 { segments.append(("剧烈晃动", seconds, .purple)) }

        return VStack(alignment: .leading, spacing: 8) {
            Text("活动强度分布")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)

            GeometryReader { geo in
                let activeSegments = segments.filter { $0.seconds > 0 }
                let spacing: CGFloat = 2
                let availableWidth = max(0, geo.size.width - spacing * CGFloat(max(0, activeSegments.count - 1)))
                HStack(spacing: spacing) {
                    ForEach(Array(activeSegments.enumerated()), id: \.offset) { _, seg in
                        let frac = Double(seg.seconds) / total
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(seg.color)
                            .frame(width: max(6, availableWidth * frac))
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    let pct = Int(((Double(seg.seconds) / total) * 100).rounded())
                    HStack(spacing: 6) {
                        Circle()
                            .fill(seg.color)
                            .frame(width: 8, height: 8)
                        Text(seg.label)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Text("\(ChineseFormat.duration(TimeInterval(seg.seconds))) (\(pct)%)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }
        }
    }

    private var metricsGrid: some View {
        let localHR = localHealthLinks.first { $0.walkID == walk.id }?.averageHeartRate ?? walk.averageHeartRate
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            metricTile("遛狗时长", ChineseFormat.duration(TimeInterval(walk.activeSeconds)), icon: "clock")
            metricTile(localHealthLinks.first { $0.walkID == walk.id }?.estimatedDistance == true ? "距离 · 含计步估算" : "步行距离", ChineseFormat.distance(walk.distanceMeters), icon: "figure.walk")
            metricTile("平均配速", ChineseFormat.pace(distanceMeters: walk.distanceMeters, durationSeconds: TimeInterval(walk.activeSeconds)), icon: "speedometer")
            if let steps = localHealthLinks.first(where: { $0.walkID == walk.id })?.stepCount {
                metricTile("我的步数", "\(steps) 步", icon: "shoeprints.fill")
            }
            metricTile("人端平均心率", localHR.map(ChineseFormat.heartRate) ?? "—", icon: "heart")
        }
    }

    private func metricTile(_ title: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(palette.primaryText)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 12)
    }

    private var eventsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("沿途事件（\(walkEvents.count)）")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button {
                    let center = walk.geoBounds?.center
                    context.insert(WalkEventEntity(
                        walkID: walk.id,
                        type: .pee,
                        timestamp: walk.startDate.addingTimeInterval(Double(walk.activeSeconds) / 2),
                        latitude: center?.latitude,
                        longitude: center?.longitude,
                        dogID: walk.dogIDs.first(where: { id in dogs.contains(where: { $0.id == id }) }) ?? walk.dogIDs.first
                    ))
                    walk.updatedAt = .now
                    _ = PersistenceHelper.save(context)
                    session.afterDataChanged(context: context)
                } label: {
                    Label("补尿", systemImage: "drop.fill")
                        .font(.caption.weight(.medium))
                }
                Button {
                    showAddPoopSheet = true
                } label: {
                    Label("补便", systemImage: "leaf.fill")
                        .font(.caption.weight(.medium))
                }
            }

            if walkEvents.isEmpty {
                Text("未记录排泄或社会化打点，可点右上角事后补记。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(walkEvents) { ev in
                    HStack(spacing: 10) {
                        Image(systemName: ev.type.systemImage)
                            .foregroundStyle(ev.type == .pee ? .blue : (ev.type == .poop ? .brown : .purple))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ev.type == .social ? "社会化 · \((ev.reaction ?? .pending).displayName)" : ev.type.displayName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.primaryText)
                            if let score = ev.stoolScore, let info = StoolScoreInfo.info(for: score) {
                                Text(info.label)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            if let note = ev.note, !note.isEmpty {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                        Spacer()
                        Text(ChineseFormat.timeOnly(ev.timestamp))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                        Button(role: .destructive) {
                            eventToDelete = ev
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("删除这条\(ev.type.displayName)事件")
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .warmCard(palette, padding: 14)
    }

    private var metadataCard: some View {
        let linkedTrip = trips.first { $0.id == walk.tripID }
        return VStack(alignment: .leading, spacing: 8) {
            Text("记录信息")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
            LabeledContent("时间", value: ChineseFormat.dateTime(walk.startDate))
            LabeledContent("狗狗", value: walk.participantNames(in: dogs))
            LabeledContent("遛狗人", value: walk.walkerName)
            LabeledContent("数据来源", value: walk.source.displayName)
            if let city = walk.cityName, !city.isEmpty {
                LabeledContent("城市", value: city)
            }
            if let linkedTrip {
                LabeledContent("所属旅行", value: linkedTrip.title)
            }
            if let note = walk.note, !note.isEmpty {
                Divider().overlay(palette.cardBorder)
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .font(.subheadline)
        .warmCard(palette, padding: 14)
    }

    private var walkPhotosCard: some View {
        let photos = walkPhotos
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("沿途照片（\(photos.count)）", systemImage: "photo.on.rectangle.angled")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if isLoadingPhotos {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    PhotosPicker(
                        selection: $pickedWalkPhotos,
                        maxSelectionCount: 6,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label("添加照片", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                }
            }

            if photos.isEmpty {
                Text("把这次出门随手拍下的狗狗瞬间挂在这里，也可以直接用作 3:4 分享卡片底图。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { idx, photo in
                            if let ui = UIImage(data: photo.imageData) {
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: ui)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 120, height: 120)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    Button {
                                        photoToDelete = photo
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.white, .black.opacity(0.55))
                                            .frame(width: 32, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                    .accessibilityLabel("移除第 \(idx + 1) 张照片")
                                }
                            }
                        }
                    }
                }
            }
        }
        .warmCard(palette, padding: 14)
    }

    private var exportSection: some View {
        VStack(spacing: 10) {
            Button {
                showShareCardSheet = true
            } label: {
                Label("生成 3:4 散步分享卡片（支持隐藏位置）", systemImage: "photo.artframe")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: max(12, palette.cardRadius - 6), style: .continuous))
                    .foregroundStyle(palette.onAccent)
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                ShareLink(
                    item: WalkPackageTransferFile(walkID: walk.id),
                    preview: SharePreview("带狗去记录 · \(ChineseFormat.dayKey(walk.startDate)).dogwalk")
                ) {
                    Label("分享 .dogwalk", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                }
                if walk.hasRoute {
                    ShareLink(
                        item: WalkGPXTransferFile(walkID: walk.id),
                        preview: SharePreview("带狗去轨迹 · \(ChineseFormat.dayKey(walk.startDate)).gpx")
                    ) {
                        Label("导出 GPX", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
                    }
                }
            }

            Button("删除本次记录", role: .destructive) {
                showDeleteConfirm = true
            }
            .font(.subheadline)
            .padding(.top, 4)
        }
    }

    private func regionFor(coords: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let minLat = lats.min() ?? 0
        let maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0
        let maxLon = lons.max() ?? 0
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.45, 0.0025),
                longitudeDelta: max((maxLon - minLon) * 1.45, 0.0025)
            )
        )
    }
}

struct WalkEditSheet: View {
    @Bindable var walk: WalkEntity
    let dogs: [DogEntity]
    let walkers: [WalkerEntity]
    let trips: [TripEntity]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @State private var placeName: String = ""
    @State private var cityName: String = ""
    @State private var note: String = ""
    @State private var selectedDogIDs: Set<UUID> = []
    @State private var selectedWalkerID: UUID?
    @State private var selectedTripID: UUID?

    var body: some View {
        NavigationStack {
            DogWalkForm {
                Section("地点") {
                    TextField("地点名称", text: $placeName)
                    TextField("城市", text: $cityName)
                }
                Section("遛狗人") {
                    Picker("遛狗人", selection: $selectedWalkerID) {
                        ForEach(walkers) { w in
                            Text(w.name).tag(Optional(w.id))
                        }
                    }
                }
                Section("参与的狗狗") {
                    ForEach(dogs) { dog in
                        Button {
                            if selectedDogIDs.contains(dog.id) { selectedDogIDs.remove(dog.id) } else { selectedDogIDs.insert(dog.id) }
                        } label: {
                            HStack {
                                Text(dog.name).foregroundStyle(.primary)
                                Spacer()
                                if selectedDogIDs.contains(dog.id) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    let archivedIDs = selectedDogIDs.filter { id in !dogs.contains(where: { $0.id == id }) }
                    if !archivedIDs.isEmpty {
                        Button(role: .destructive) {
                            for id in archivedIDs { selectedDogIDs.remove(id) }
                        } label: {
                            Label("移除已删除的历史档案标记（\(archivedIDs.count)）", systemImage: "person.crop.circle.badge.minus")
                        }
                    }
                }
                if !trips.isEmpty {
                    Section("归属旅行日记") {
                        Picker("旅行", selection: $selectedTripID) {
                            Text("未归属").tag(Optional<UUID>.none)
                            ForEach(trips) { trip in
                                Text(trip.title).tag(Optional(trip.id))
                            }
                        }
                    }
                }
                Section("备注") {
                    TextField("补充备注", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                placeName = walk.placeName ?? ""
                cityName = walk.cityName ?? ""
                note = walk.note ?? ""
                selectedDogIDs = Set(walk.dogIDs)
                selectedWalkerID = walk.walkerID ?? walkers.first(where: \.isMe)?.id
                selectedTripID = walk.tripID
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmedPlace = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedCity = cityName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        walk.placeName = trimmedPlace.isEmpty ? nil : trimmedPlace
                        walk.cityName = trimmedCity.isEmpty ? nil : trimmedCity
                        walk.note = trimmedNote.isEmpty ? nil : trimmedNote
                        let orderedLiving = dogs.map(\.id).filter { selectedDogIDs.contains($0) }
                        let preservedArchived = walk.dogIDs.filter { selectedDogIDs.contains($0) && !orderedLiving.contains($0) }
                        walk.dogIDs = orderedLiving + preservedArchived
                        if let w = walkers.first(where: { $0.id == selectedWalkerID }) {
                            walk.walkerID = w.id
                            walk.walkerName = w.name
                        }
                        if walk.tripID != selectedTripID {
                            if let oldID = walk.tripID, let oldTrip = trips.first(where: { $0.id == oldID }) {
                                oldTrip.walkIDs.removeAll { $0 == walk.id }
                                oldTrip.updatedAt = .now
                            }
                            if let newID = selectedTripID, let newTrip = trips.first(where: { $0.id == newID }) {
                                if !newTrip.walkIDs.contains(walk.id) { newTrip.walkIDs.append(walk.id) }
                                newTrip.updatedAt = .now
                            }
                            walk.tripID = selectedTripID
                        }
                        walk.updatedAt = .now
                        _ = PersistenceHelper.save(context)
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
