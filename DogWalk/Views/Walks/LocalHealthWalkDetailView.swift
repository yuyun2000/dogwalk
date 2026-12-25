import CoreLocation
import DogWalkCore
import MapKit
import SwiftData
import SwiftUI

/// 本机专属 Apple 健康补录记录详情页（驻留于 `DogWalkLocalHealth.store`，不参与 iCloud 同步与 Agent 目录导出）。
struct LocalHealthWalkDetailView: View {
    @Bindable var walk: LocalHealthWalkEntity

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]

    @Query(sort: \WalkEventEntity.timestamp) private var allEvents: [WalkEventEntity]
    @State private var camera: MapCameraPosition = .automatic
    @State private var cachedRouteCoords: [CLLocationCoordinate2D] = []
    @State private var showDeleteConfirm = false

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.red)
                    Text("仅存本机 · 来自 Apple 健康（不同步 iCloud，不写入 Agent 目录）")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .warmCard(palette, padding: 12)

                ZStack {
                    Map(position: $camera) {
                        if cachedRouteCoords.count > 1 {
                            MapPolyline(coordinates: cachedRouteCoords)
                                .stroke(palette.accent, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .mapStyle(.standard(elevation: .realistic))

                    if cachedRouteCoords.isEmpty {
                        Text("本次 Apple 健康记录未包含 GPS 路线")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    }
                }
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    metricTile("遛狗时长", ChineseFormat.duration(TimeInterval(walk.activeSeconds)), icon: "clock")
                    metricTile("步行距离", ChineseFormat.distance(walk.distanceMeters), icon: "figure.walk")
                    metricTile("平均配速", ChineseFormat.pace(distanceMeters: walk.distanceMeters, durationSeconds: TimeInterval(walk.activeSeconds)), icon: "speedometer")
                    if let bpm = walk.averageHeartRate { metricTile("人端平均心率", ChineseFormat.heartRate(bpm), icon: "heart") }
                    if let steps = walk.stepCount { metricTile("我的步数", "\(steps) 步", icon: "shoeprints.fill") }
                }
                let marks = allEvents.filter { $0.walkID == walk.id }
                if !marks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("散步打点").font(.headline)
                        ForEach(marks) { event in
                            LabeledContent(event.type.displayName, value: event.timestamp.formatted(date: .omitted, time: .shortened))
                        }
                    }.warmCard(palette)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("记录信息")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    LabeledContent("时间", value: ChineseFormat.dateTime(walk.startDate))
                    LabeledContent("狗狗", value: walk.participantNames(in: dogs))
                    LabeledContent("遛狗人", value: walk.walkerName)
                    LabeledContent("数据来源", value: "Apple 健康（本机隔离）")
                    if let city = walk.cityName, !city.isEmpty {
                        LabeledContent("城市", value: city)
                    }
                }
                .font(.subheadline)
                .warmCard(palette)

                VStack(alignment: .leading, spacing: 8) {
                    Text("备注")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    TextField("记录这次散步的趣事…", text: Binding(
                        get: { walk.note ?? "" },
                        set: {
                            walk.note = $0.isEmpty ? nil : $0
                            walk.updatedAt = .now
                            _ = PersistenceHelper.save(context)
                        }
                    ), axis: .vertical)
                    .lineLimit(2...5)
                    .padding(10)
                    .background(palette.innerChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .warmCard(palette)
            }
            .padding(16)
        }
        .dogWalkCanvas(palette)
        .navigationTitle(walk.placeName ?? walk.cityName ?? "Apple 健康补录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("删除这条本机记录")
            }
        }
        .confirmationDialog("删除这条本机 Apple 健康补录？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除（不影响系统健康 App 原记录）", role: .destructive) {
                for event in allEvents where event.walkID == walk.id { context.delete(event) }
                let exposures = (try? context.fetch(FetchDescriptor<SocialExposureEntity>())) ?? []
                for item in exposures where item.walkID == walk.id { context.delete(item) }
                context.delete(walk)
                _ = PersistenceHelper.save(context)
                session.afterDataChanged(context: context)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .task(id: walk.id) {
            let coords = walk.routePoints.map(\.mapDisplayCoordinate)
            cachedRouteCoords = coords
            if !coords.isEmpty {
                let minLat = coords.map(\.latitude).min() ?? 0
                let maxLat = coords.map(\.latitude).max() ?? 0
                let minLon = coords.map(\.longitude).min() ?? 0
                let maxLon = coords.map(\.longitude).max() ?? 0
                camera = .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                    span: MKCoordinateSpan(
                        latitudeDelta: max(0.004, (maxLat - minLat) * 1.45),
                        longitudeDelta: max(0.004, (maxLon - minLon) * 1.45)
                    )
                ))
            }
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
}
