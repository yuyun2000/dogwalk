import DogWalkCore
import MapKit
import SwiftData
import SwiftUI

private struct CachedWalkPolyline: Identifiable {
    let id: UUID
    let coords: [CLLocationCoordinate2D]
}

struct FootprintsAndTripsView: View {
    enum Mode: String, CaseIterable {
        case footprints = "足迹地图"
        case trips = "旅行日记"
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \WalkEntity.startDate, order: .reverse) private var walks: [WalkEntity]
    @Query(sort: \LocalHealthWalkEntity.startDate, order: .reverse) private var localHealthWalks: [LocalHealthWalkEntity]
    @Query(sort: \TripEntity.startDate, order: .reverse) private var trips: [TripEntity]

    @State private var mode: Mode = .footprints
    @State private var camera: MapCameraPosition = .automatic
    @State private var hasAppliedInitialCamera = false
    @State private var locating = false
    @State private var nearbyCoordinate: CLLocationCoordinate2D?
    @State private var locationMessage: String?
    @State private var selectedPlaceID: String?
    @State private var showCreateTripSheet = false

    @State private var cachedClusters: [PlaceCluster] = []
    @State private var cachedCityCount = 0
    @State private var cachedDistanceMeters = 0.0
    @State private var cachedTripSuggestions: [TripSuggestion] = []
    @State private var cachedPolylines: [CachedWalkPolyline] = []

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var homeCoordKey: String {
        "\(settings.homeLatitude ?? 999)-\(settings.homeLongitude ?? 999)"
    }

    private var refreshKey: String {
        let latestWalk = walks.first?.updatedAt.timeIntervalSince1970 ?? 0
        let latestLocal = localHealthWalks.first?.updatedAt.timeIntervalSince1970 ?? 0
        let latestTrip = trips.first?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(walks.count)-\(latestWalk)-\(localHealthWalks.count)-\(latestLocal)-\(trips.count)-\(latestTrip)-\(homeCoordKey)-\(settings.tripDistanceThresholdKm)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("模式", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if mode == .footprints {
                    footprintsContent
                } else {
                    tripsContent
                }
            }
            .dogWalkCanvas(palette)
            .navigationTitle("足迹与旅行")
            .toolbar {
                if mode == .trips {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showCreateTripSheet = true
                        } label: {
                            Label("新建旅行", systemImage: "plus")
                        }
                    }
                }
            }
            .sheet(isPresented: $showCreateTripSheet) {
                CreateTripSheet(allWalks: walks.filter { $0.source != .healthKit }, existingTrips: trips)
            }
            .onChange(of: homeCoordKey) { _, _ in
                if settings.homeCoordinate != nil {
                    applyDefaultCamera(animated: true)
                }
            }
            .task(id: refreshKey) {
                // 地图和统计可展示本机健康补录，写入同步库的旅行不能引用这些记录。
                let tripWalks = walks.filter { $0.source != .healthKit }.map { $0.toSummaryDTO() }
                let summaries = tripWalks + localHealthWalks.map { $0.toSummaryDTO() }
                cachedClusters = PlaceClusterEngine.cluster(walks: summaries)
                cachedCityCount = Set(summaries.compactMap(\.cityName).filter { !$0.isEmpty }).count
                cachedDistanceMeters = summaries.reduce(0.0) { $0 + $1.distanceMeters }
                cachedTripSuggestions = PlaceClusterEngine.detectTripSuggestions(
                    walks: tripWalks,
                    existingTrips: trips.map { $0.toDTO() },
                    homeCenter: settings.homeCoordinate,
                    thresholdKm: settings.tripDistanceThresholdKm
                )
                // 仅对最近 60 条含轨迹的记录按每条 ≤80 点降采样用于总览叠加，避免上千条轨迹卡死 MapKit
                var lines: [CachedWalkPolyline] = []
                for walk in walks where walk.hasRoute {
                    let sampled = GeoMath.downsample(points: walk.routePoints, maxPoints: 80)
                    if sampled.count > 1 {
                        lines.append(CachedWalkPolyline(
                            id: walk.id,
                            coords: sampled.map(\.mapDisplayCoordinate)
                        ))
                    }
                    if lines.count >= 60 { break }
                }
                if lines.count < 60 {
                    for localWalk in localHealthWalks where localWalk.hasRoute {
                        let sampled = GeoMath.downsample(points: localWalk.routePoints, maxPoints: 80)
                        if sampled.count > 1 {
                            lines.append(CachedWalkPolyline(
                                id: localWalk.id,
                                coords: sampled.map(\.mapDisplayCoordinate)
                            ))
                        }
                        if lines.count >= 60 { break }
                    }
                }
                cachedPolylines = lines
                if !hasAppliedInitialCamera {
                    applyDefaultCamera(animated: false)
                }
            }
        }
    }

    /// 浏览足迹只使用常住地或历史轨迹，不为初始视角申请定位。
    private func applyDefaultCamera(animated: Bool) {
        clearSelection()
        let home = settings.homeCoordinate
        let recent = walks.lazy.compactMap { $0.geoBounds?.center }.first(where: \.isValid)
        guard let center = home?.isValid == true ? home : recent else { return }
        hasAppliedInitialCamera = true
        focus(on: center.mapDisplayCoordinate, animated: animated)
    }

    private func focus(on center: CLLocationCoordinate2D, meters: Double = 1600, animated: Bool = true) {
        let region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: meters,
            longitudinalMeters: meters
        )
        if animated {
            withAnimation { camera = .region(region) }
        } else {
            camera = .region(region)
        }
    }

    private func clearSelection() {
        locating = false
        locationMessage = nil
        nearbyCoordinate = nil
        selectedPlaceID = nil
    }

    private func select(_ place: PlaceCluster) {
        clearSelection()
        selectedPlaceID = place.id
        if let center = place.centroid {
            focus(on: center.mapDisplayCoordinate, meters: 1200)
        }
    }

    private func requestNearby() {
        clearSelection()
        if session.locationAuthStatus == .denied || session.locationAuthStatus == .restricted {
            locationMessage = "定位未开启。仍可查看历史足迹，想看附近可在系统设置中允许定位。"
            return
        }
        locating = true
        session.requestCurrentLocationOnce()
        showNearbyIfReady()
    }

    private func showNearbyIfReady() {
        guard locating, session.locationAuthStatus == .authorizedWhenInUse || session.locationAuthStatus == .authorizedAlways,
              let loc = session.latestLocation, loc.horizontalAccuracy >= 0,
              abs(loc.timestamp.timeIntervalSinceNow) <= 120 else { return }
        locating = false
        nearbyCoordinate = loc.coordinate.wgs84ToMapDisplay
        focus(on: loc.coordinate.wgs84ToMapDisplay)
    }

    private func applyOverviewCamera() {
        clearSelection()
        var coords: [CLLocationCoordinate2D] = cachedClusters.compactMap { place in
            place.centroid?.mapDisplayCoordinate
        }
        if let home = settings.homeCoordinate, home.isValid {
            coords.append(home.mapDisplayCoordinate)
        }
        guard !coords.isEmpty else {
            applyDefaultCamera(animated: true)
            return
        }
        if coords.count == 1, let only = coords.first {
            withAnimation {
                camera = .region(MKCoordinateRegion(center: only, latitudinalMeters: 2000, longitudinalMeters: 2000))
            }
            return
        }
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let minLat = lats.min() ?? 0
        let maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0
        let maxLon = lons.max() ?? 0
        withAnimation {
            camera = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                span: MKCoordinateSpan(
                    latitudeDelta: max((maxLat - minLat) * 1.45, 0.015),
                    longitudeDelta: max((maxLon - minLon) * 1.45, 0.015)
                )
            ))
        }
    }

    // MARK: - 足迹地图模式

    private var footprintsContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    Map(position: $camera) {
                        if let nearbyCoordinate {
                            Annotation("上次定位", coordinate: nearbyCoordinate) {
                                Circle().fill(.blue).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                            }
                        }

                        ForEach(cachedPolylines) { line in
                            MapPolyline(coordinates: line.coords)
                                .stroke(palette.accent.opacity(0.85), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                        }

                        if let home = settings.homeCoordinate, home.isValid {
                            Annotation(
                                settings.homeLabel.isEmpty ? "家" : settings.homeLabel,
                                coordinate: home.mapDisplayCoordinate
                            ) {
                                Button {
                                    applyDefaultCamera(animated: true)
                                } label: {
                                    HomeMapPinView()
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(cachedClusters) { place in
                            if let centroid = place.centroid {
                                let displayCoord = centroid.mapDisplayCoordinate
                                Annotation(place.title, coordinate: displayCoord) {
                                    Button {
                                        select(place)
                                    } label: {
                                        Text("\(place.visitCount)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(selectedPlaceID == place.id ? .white : palette.onAccent)
                                            .frame(width: 26, height: 26)
                                            .background(selectedPlaceID == place.id ? Color.orange : palette.accent, in: Circle())
                                            .overlay(Circle().stroke(.white, lineWidth: 2))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(place.title)，去过 \(place.visitCount) 次")
                                }
                            }
                        }
                    }
                    .mapStyle(.standard(elevation: .realistic))
                    .mapControls {
                        MapCompass()
                        MapScaleView()
                    }

                    // 右下角「附近 / 全景」快捷视角切换
                    HStack(spacing: 6) {
                        if settings.homeCoordinate != nil {
                            Button {
                                applyDefaultCamera(animated: true)
                            } label: {
                                Image(systemName: "house.fill")
                                    .font(.caption)
                                    .frame(width: 32, height: 32)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("家附近")
                        }
                        Button(action: requestNearby) {
                            Label(locating ? "定位中" : "附近", systemImage: "location.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(locating)

                        if cachedClusters.count >= 2 || (cachedClusters.count >= 1 && settings.homeCoordinate != nil) {
                            Button {
                                applyOverviewCamera()
                            } label: {
                                Label("全景", systemImage: "globe.asia.australia")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
                .onChange(of: session.locationAuthStatus) { _, status in
                    if locating, status != .notDetermined { requestNearby() }
                }
                .onChange(of: session.latestLocation) { _, _ in showNearbyIfReady() }
                .onChange(of: session.lastLocationErrorDate) { _, _ in
                    if locating {
                        locating = false
                        locationMessage = "暂时无法定位，请检查定位权限或稍后再试。"
                    }
                }
                .task(id: locating && session.locationAuthStatus != .notDetermined) {
                    guard locating, session.locationAuthStatus != .notDetermined else { return }
                    try? await Task.sleep(for: .seconds(12))
                    guard !Task.isCancelled, locating else { return }
                    locating = false
                    locationMessage = "暂时无法定位，请稍后再试。"
                }
                .onDisappear { locating = false }

                if let locationMessage {
                    Text(locationMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                if let selected = cachedClusters.first(where: { $0.id == selectedPlaceID }) {
                    PlaceSocialRecap(place: selected, palette: palette)
                }

                HStack(spacing: 10) {
                    footprintMetric(title: "去过地点", value: "\(cachedClusters.count) 处", icon: "mappin.and.ellipse")
                    footprintMetric(title: "解锁城市", value: "\(cachedCityCount) 座", icon: "building.2")
                    footprintMetric(title: "累计里程", value: ChineseFormat.distance(cachedDistanceMeters), icon: "figure.walk")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("带狗狗去过的地方")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .padding(.top, 4)

                    if cachedClusters.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "map")
                                .font(.title)
                                .foregroundStyle(palette.secondaryText)
                            Text("带狗出门记录几次轨迹后，这里会自动汇总去过的每个公园和城市。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .warmCard(palette, padding: 14)
                    } else {
                        ForEach(cachedClusters) { place in
                            Button {
                                select(place)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(selectedPlaceID == place.id ? Color.orange : palette.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(place.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(palette.primaryText)
                                        Text([place.city, "最近 \(ChineseFormat.shortMonthDay(place.lastVisited))", ChineseFormat.distance(place.totalDistanceMeters)]
                                            .compactMap { $0 }
                                            .joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    Spacer()
                                    Text("去过 \(place.visitCount) 次")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(palette.accent.opacity(0.14), in: Capsule())
                                        .foregroundStyle(palette.accent)
                                }
                                .warmCard(palette, padding: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func footprintMetric(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 12)
    }

    // MARK: - 旅行日记模式

    private var tripsContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !cachedTripSuggestions.isEmpty {
                    ForEach(cachedTripSuggestions) { suggestion in
                        tripSuggestionCard(suggestion)
                    }
                }

                if trips.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "suitcase.rolling")
                            .font(.largeTitle)
                            .foregroundStyle(palette.secondaryText)
                        Text("还没有狗狗旅行日记")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Text("在「设置」里标记常住地后，带狗去离家超过 \(Int(settings.tripDistanceThresholdKm)) 公里的地方会自动建议创建旅行，也可以点右上角手动新建。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                        Button {
                            showCreateTripSheet = true
                        } label: {
                            Text("新建一次旅行")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(palette.accent, in: Capsule())
                                .foregroundStyle(palette.onAccent)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .padding(.horizontal, 16)
                    .warmCard(palette)
                } else {
                    ForEach(trips) { trip in
                        NavigationLink {
                            TripDetailView(trip: trip)
                        } label: {
                            TripSummaryCard(
                                trip: trip,
                                linkedWalks: walks.filter { trip.walkIDs.contains($0.id) || $0.tripID == trip.id },
                                palette: palette
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }

    private func tripSuggestionCard(_ suggestion: TripSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.orange)
                Text("发现远途出行（离家约 \(Int(suggestion.distanceFromHomeKm.rounded())) 公里）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text("带狗狗去了「\(suggestion.suggestedTitle)」，包含 \(suggestion.matchingWalkIDs.count) 次遛狗轨迹，要整理成一篇旅行日记吗？")
                .font(.subheadline)
                .foregroundStyle(palette.primaryText)
            Button("一键创建「\(suggestion.suggestedTitle)」") {
                let trip = TripEntity(
                    title: suggestion.suggestedTitle,
                    startDate: suggestion.startDate,
                    endDate: suggestion.endDate,
                    city: suggestion.city,
                    walkIDs: suggestion.matchingWalkIDs
                )
                context.insert(trip)
                for walk in walks where suggestion.matchingWalkIDs.contains(walk.id) {
                    if let oldID = walk.tripID, let oldTrip = trips.first(where: { $0.id == oldID }) {
                        oldTrip.walkIDs.removeAll { $0 == walk.id }
                        oldTrip.updatedAt = .now
                    }
                    walk.tripID = trip.id
                    walk.updatedAt = .now
                }
                _ = PersistenceHelper.save(context)
                session.afterDataChanged(context: context)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous).stroke(Color.orange.opacity(0.32), lineWidth: 1))
    }
}

/// 只有选中地点才查询社会化打点，反馈始终跟随用户补选的反应。
private struct PlaceSocialRecap: View {
    let place: PlaceCluster
    let palette: DogWalkThemePalette
    @Query private var allEvents: [WalkEventEntity]
    @Query private var items: [SocialItemEntity]
    @Query private var dogs: [DogEntity]

    var body: some View {
        let socialEvents = allEvents.filter { $0.typeRaw == "social" && $0.walkID != nil }
        let nearby = PlaceClusterEngine.recentSocialEvents(for: place, events: socialEvents.map { $0.toDTO() })
        if !nearby.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(place.title) · 最近的社会化接触")
                    .font(.subheadline.weight(.semibold))
                Text("仅显示距标记 200 米内的打点")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                ForEach(nearby) { event in
                    let title = items.first { $0.id == event.socialItemID }?.title ?? event.note ?? "社会化接触"
                    let dog: String? = event.dogID.map { id in
                        dogs.first { $0.id == id }?.name ?? "历史档案"
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.subheadline).lineLimit(2)
                            Text([dog, ChineseFormat.dateTime(event.timestamp)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Text((event.reaction ?? .pending).displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(event.reaction == .afraid ? Color.orange : palette.primaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .foregroundStyle(palette.primaryText)
            .warmCard(palette, padding: 14)
        }
    }
}

struct TripSummaryCard: View {
    let trip: TripEntity
    let linkedWalks: [WalkEntity]
    let palette: DogWalkThemePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(trip.title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let city = trip.city, !city.isEmpty {
                    Text(city)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(palette.accent)
                }
            }
            Text("\(ChineseFormat.fullDate(trip.startDate)) – \(ChineseFormat.shortMonthDay(trip.endDate))")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 14) {
                Label("\(linkedWalks.count) 次遛狗", systemImage: "figure.walk")
                let totalDist = linkedWalks.reduce(0.0) { $0 + $1.distanceMeters }
                Label(ChineseFormat.distance(totalDist), systemImage: "map")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText.opacity(0.6))
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
        }
        .warmCard(palette, padding: 15)
    }
}

struct CreateTripSheet: View {
    let allWalks: [WalkEntity]
    let existingTrips: [TripEntity]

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
            DogWalkForm {
                Section("旅行信息") {
                    TextField("标题（如：惠州海边周末）", text: $title)
                    TextField("目的地城市（如：惠州市）", text: $city)
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    DatePicker("结束日期", selection: $endDate, in: startDate..., displayedComponents: .date)
                }
                Section("简介（可选）") {
                    TextField("这次带狗出门的整体记录", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle("新建旅行日记")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: startDate) { _, newStart in
                if endDate < newStart {
                    endDate = newStart
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        let startOfFirst = ChineseFormat.calendar.startOfDay(for: startDate)
                        let endOfLast = ChineseFormat.calendar.date(byAdding: .day, value: 1, to: ChineseFormat.calendar.startOfDay(for: endDate)) ?? endDate
                        let autoWalks = allWalks.filter { $0.startDate >= startOfFirst && $0.startDate < endOfLast }
                        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trip = TripEntity(
                            title: trimmedTitle.isEmpty ? "带狗旅行" : trimmedTitle,
                            startDate: startDate,
                            endDate: max(startDate, endDate),
                            city: trimmedCity.isEmpty ? nil : trimmedCity,
                            note: trimmedNote.isEmpty ? nil : trimmedNote,
                            walkIDs: autoWalks.map(\.id)
                        )
                        context.insert(trip)
                        for w in autoWalks {
                            if let oldID = w.tripID, let oldTrip = existingTrips.first(where: { $0.id == oldID }) {
                                oldTrip.walkIDs.removeAll { $0 == w.id }
                                oldTrip.updatedAt = .now
                            }
                            w.tripID = trip.id
                            w.updatedAt = .now
                        }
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
