import DogWalkCore
import MapKit
import PhotosUI
import SwiftData
import SwiftUI

private struct TripRoutePolyline: Identifiable {
    let id: UUID
    let coords: [CLLocationCoordinate2D]
}

struct TripDetailView: View {
    @Bindable var trip: TripEntity

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \WalkEntity.startDate) private var allWalks: [WalkEntity]
    @Query(sort: \TripEntryEntity.day) private var allEntries: [TripEntryEntity]
    @Query(sort: \MediaPhotoEntity.sortOrder) private var allMediaPhotos: [MediaPhotoEntity]

    @State private var showAddEntrySheet = false
    @State private var showEditTripSheet = false
    @State private var showDeleteConfirm = false
    @State private var entryToDelete: TripEntryEntity?
    @State private var camera: MapCameraPosition = .automatic
    @State private var cachedPolylines: [TripRoutePolyline] = []

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var linkedWalks: [WalkEntity] {
        allWalks.filter { trip.walkIDs.contains($0.id) || $0.tripID == trip.id }
    }

    private var entries: [TripEntryEntity] {
        allEntries.filter { $0.tripID == trip.id }
    }

    private var routeCacheKey: String {
        let ids = linkedWalks.map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: ",")
        return "\(trip.updatedAt.timeIntervalSince1970)-\(ids)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                tripRouteMap
                summaryCard
                walksInTripCard
                diaryTimelineSection
            }
            .padding(16)
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(trip.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showAddEntrySheet = true
                    } label: {
                        Label("写一篇日记", systemImage: "square.and.pencil")
                    }
                    Button {
                        showEditTripSheet = true
                    } label: {
                        Label("编辑旅行信息", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除旅行", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多旅行操作")
            }
        }
        .task(id: routeCacheKey) {
            var lines: [TripRoutePolyline] = []
            var allCoords: [CLLocationCoordinate2D] = []
            for walk in linkedWalks where walk.hasRoute {
                let coords = GeoMath.downsample(points: walk.routePoints, maxPoints: 120)
                    .map(\.mapDisplayCoordinate)
                if coords.count > 1 {
                    lines.append(TripRoutePolyline(id: walk.id, coords: coords))
                    allCoords.append(contentsOf: coords)
                }
            }
            cachedPolylines = lines
            if allCoords.count > 1 {
                let lats = allCoords.map(\.latitude)
                let lons = allCoords.map(\.longitude)
                if let minLat = lats.min(), let maxLat = lats.max(), let minLon = lons.min(), let maxLon = lons.max() {
                    camera = .region(MKCoordinateRegion(
                        center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                        span: MKCoordinateSpan(
                            latitudeDelta: max((maxLat - minLat) * 1.45, 0.005),
                            longitudeDelta: max((maxLon - minLon) * 1.45, 0.005)
                        )
                    ))
                }
            }
        }
        .sheet(isPresented: $showAddEntrySheet) {
            AddTripEntrySheet(trip: trip)
        }
        .sheet(isPresented: $showEditTripSheet) {
            EditTripSheet(trip: trip)
        }
        .confirmationDialog("删除这篇旅行日记？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除旅行（保留遛狗记录）", role: .destructive) {
                for w in linkedWalks {
                    w.tripID = nil
                    w.updatedAt = .now
                }
                for e in entries {
                    MediaPhotoStore.deletePhotos(ownerKind: MediaPhotoEntity.tripEntryOwnerKind, ownerID: e.id, in: context)
                    context.delete(e)
                }
                context.delete(trip)
                _ = PersistenceHelper.save(context)
                session.afterDataChanged(context: context)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "删除这条旅行日记？",
            isPresented: Binding(
                get: { entryToDelete != nil },
                set: { if !$0 { entryToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除日记与附图", role: .destructive) {
                if let entry = entryToDelete {
                    MediaPhotoStore.deletePhotos(ownerKind: MediaPhotoEntity.tripEntryOwnerKind, ownerID: entry.id, in: context)
                    context.delete(entry)
                    trip.updatedAt = .now
                    _ = PersistenceHelper.save(context)
                    session.afterDataChanged(context: context)
                    entryToDelete = nil
                }
            }
            Button("取消", role: .cancel) { entryToDelete = nil }
        } message: {
            Text("删除后本条文字与附图无法撤销。")
        }
    }

    private var tripRouteMap: some View {
        ZStack {
            Map(position: $camera) {
                ForEach(cachedPolylines) { line in
                    MapPolyline(coordinates: line.coords)
                        .stroke(palette.accent, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            if cachedPolylines.isEmpty {
                Text("本次旅行暂无关联轨迹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(ChineseFormat.fullDate(trip.startDate)) – \(ChineseFormat.shortMonthDay(trip.endDate))")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let city = trip.city, !city.isEmpty {
                    Text(city)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            if let note = trip.note, !note.isEmpty {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }
            let totalSec = linkedWalks.reduce(0) { $0 + $1.activeSeconds }
            let totalDist = linkedWalks.reduce(0.0) { $0 + $1.distanceMeters }
            HStack(spacing: 16) {
                Label("\(linkedWalks.count) 次散步", systemImage: "figure.walk")
                Label(ChineseFormat.duration(TimeInterval(totalSec)), systemImage: "clock")
                Label(ChineseFormat.distance(totalDist), systemImage: "map")
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 14)
    }

    private var walksInTripCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("关联的遛狗轨迹（\(linkedWalks.count)）")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
            if linkedWalks.isEmpty {
                Text("在遛狗详情页的「编辑」里可以把任意一次遛狗归入本次旅行。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(linkedWalks) { walk in
                    NavigationLink {
                        WalkDetailView(walk: walk)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(walk.placeName ?? "户外散步")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(ChineseFormat.dateTime(walk.startDate))
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Text("\(ChineseFormat.duration(TimeInterval(walk.activeSeconds))) · \(ChineseFormat.distance(walk.distanceMeters))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText.opacity(0.6))
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .warmCard(palette, padding: 14)
    }

    private var diaryTimelineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("每日旅行日记（\(entries.count)）")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button {
                    showAddEntrySheet = true
                } label: {
                    Label("写一条", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.medium))
                }
            }

            if entries.isEmpty {
                VStack(spacing: 8) {
                    Text("用几张照片和两句话记录狗狗这一天的发现。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .warmCard(palette, padding: 14)
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(ChineseFormat.fullDate(entry.day))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                            Spacer()
                            Button(role: .destructive) {
                                entryToDelete = entry
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("删除这条旅行日记")
                        }

                        let entryPhotos = allMediaPhotos.filter {
                            $0.ownerKind == MediaPhotoEntity.tripEntryOwnerKind && $0.ownerID == entry.id
                        }
                        if !entryPhotos.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(entryPhotos) { photo in
                                        if let img = UIImage(data: photo.imageData) {
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 148, height: 148)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        }
                                    }
                                }
                            }
                        }

                        if !entry.text.isEmpty {
                            Text(entry.text)
                                .font(.subheadline)
                                .foregroundStyle(palette.primaryText)
                        }
                    }
                    .warmCard(palette, padding: 14)
                }
            }
        }
    }
}

struct EditTripSheet: View {
    @Bindable var trip: TripEntity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @State private var title = ""
    @State private var city = ""
    @State private var startDate = Date()
    @State private var endDate = Date()
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("旅行信息") {
                    TextField("标题", text: $title)
                    TextField("目的地城市", text: $city)
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    DatePicker("结束日期", selection: $endDate, in: startDate..., displayedComponents: .date)
                }
                Section("简介") {
                    TextField("这次带狗出门的整体记录", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("编辑旅行信息")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                title = trip.title
                city = trip.city ?? ""
                startDate = trip.startDate
                endDate = max(trip.startDate, trip.endDate)
                note = trip.note ?? ""
            }
            .onChange(of: startDate) { _, newStart in
                if endDate < newStart { endDate = newStart }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        trip.title = trimmedTitle.isEmpty ? "带狗旅行" : trimmedTitle
                        trip.city = trimmedCity.isEmpty ? nil : trimmedCity
                        trip.startDate = startDate
                        trip.endDate = max(startDate, endDate)
                        trip.note = trimmedNote.isEmpty ? nil : trimmedNote
                        trip.updatedAt = .now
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

struct AddTripEntrySheet: View {
    let trip: TripEntity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @State private var day = Date()
    @State private var text = ""
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var previewDatas: [Data] = []
    @State private var assetIDs: [String] = []
    @State private var isLoadingPhotos = false
    @State private var photoLoadTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("日期与文字") {
                    DatePicker("日期", selection: $day, displayedComponents: .date)
                    TextField("记下今天带狗去了哪里、遇到了什么趣事…", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                }

                Section("照片（最多 6 张）") {
                    HStack {
                        PhotosPicker(
                            selection: $pickedItems,
                            maxSelectionCount: 6,
                            matching: .images,
                            photoLibrary: .shared()
                        ) {
                            Label("从相册选择照片", systemImage: "photo.on.rectangle.angled")
                        }
                        Spacer()
                        if isLoadingPhotos {
                            ProgressView().controlSize(.small)
                        }
                    }
                    if !previewDatas.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(previewDatas.enumerated()), id: \.offset) { _, data in
                                    if let img = UIImage(data: data) {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 96, height: 96)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("新增旅行日记")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                day = max(trip.startDate, min(trip.endDate, Date()))
            }
            .onDisappear {
                photoLoadTask?.cancel()
            }
            .onChange(of: pickedItems) { _, items in
                photoLoadTask?.cancel()
                guard !items.isEmpty else {
                    previewDatas = []
                    assetIDs = []
                    isLoadingPhotos = false
                    return
                }
                isLoadingPhotos = true
                photoLoadTask = Task {
                    var loaded: [Data] = []
                    var ids: [String] = []
                    for item in items {
                        if Task.isCancelled { return }
                        if let id = item.itemIdentifier { ids.append(id) }
                        if let raw = try? await item.loadTransferable(type: Data.self) {
                            let compressed = await Task.detached(priority: .userInitiated) {
                                ImageDownsampler.downsampleJPEG(data: raw, maxPixelSize: 1600, quality: 0.78)
                            }.value
                            if let compressed {
                                loaded.append(compressed)
                            }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    previewDatas = loaded
                    assetIDs = ids
                    isLoadingPhotos = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let entry = TripEntryEntity(
                            tripID: trip.id,
                            day: day,
                            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                            photoAssetIDs: assetIDs,
                            inlinePhotoDatas: []
                        )
                        context.insert(entry)
                        for (idx, data) in previewDatas.enumerated() {
                            let assetID = assetIDs.indices.contains(idx) ? assetIDs[idx] : nil
                            context.insert(MediaPhotoEntity(
                                ownerKind: MediaPhotoEntity.tripEntryOwnerKind,
                                ownerID: entry.id,
                                sortOrder: idx,
                                assetID: assetID,
                                imageData: data
                            ))
                        }
                        trip.updatedAt = .now
                        _ = PersistenceHelper.save(context)
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(isLoadingPhotos || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && previewDatas.isEmpty))
                }
            }
        }
    }
}
