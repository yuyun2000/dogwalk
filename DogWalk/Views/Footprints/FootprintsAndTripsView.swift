import DogWalkCore
import MapKit
import SwiftData
import SwiftUI

private struct CachedWalkPolyline: Identifiable {
    let id = UUID()
    let highlighted: Bool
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
    @Query(sort: \DogEntity.name) private var dogs: [DogEntity]
    @State private var period = FootprintPeriod.latest
    @State private var dogID: UUID?
    @State private var coverageMode = false
    @State private var showDates = false
    @State private var singleDay = false
    @State private var chooseTime = false
    @State private var from = Date.now
    @State private var through = Date.now
    @State private var visibleMapWidth = 0.0
    @State private var cells: [FootprintCoverage.Cell] = []
    @State private var matches = 0
    @State private var recentDate: Date?
    @State private var drawn = 0
    @State private var collarCount = 0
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
        var hash = Hasher()
        for w in walks { hash.combine(w.id); hash.combine(w.updatedAt) }
        for w in localHealthWalks { hash.combine(w.id); hash.combine(w.updatedAt) }
        hash.combine(period)
        hash.combine(dogID)
        return "\(hash.finalize())-\(trips.count)-\(trips.first?.updatedAt.timeIntervalSince1970 ?? 0)-\(homeCoordKey)-\(settings.tripDistanceThresholdKm)"
    }

    var embedded = false

    var body: some View {
        if embedded {
            page
        } else {
            NavigationStack { page }
        }
    }

    private var page: some View {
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
            let summaries = period.select(tripWalks + localHealthWalks.map { $0.toSummaryDTO() }, dogID: dogID)
            matches = summaries.count
            recentDate = summaries.first?.startDate
            cachedClusters = timeWindow ? [] : PlaceClusterEngine.cluster(walks: summaries)
            cachedCityCount = Set(summaries.compactMap(\.cityName).filter { !$0.isEmpty }).count
            cachedDistanceMeters = summaries.reduce(0.0) { $0 + $1.distanceMeters }
            cachedTripSuggestions = PlaceClusterEngine.detectTripSuggestions(
                walks: tripWalks,
                existingTrips: trips.map { $0.toDTO() },
                homeCenter: settings.homeCoordinate,
                thresholdKm: settings.tripDistanceThresholdKm
            )
            let cloud = Dictionary(walks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let local = Dictionary(localHealthWalks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var lines: [CachedWalkPolyline] = []
            var coverage = FootprintCoverage()
            var count = 0
            var collars = 0
            for summary in summaries {
                guard !Task.isCancelled else { return }
                // With multiple dogs the legacy record cannot identify which one wore the collar.
                let canUseCollar = dogID == nil || summary.dogIDs.count == 1
                let dogParts = canUseCollar ? FootprintMap.segments(period.visiblePoints(cloud[summary.id]?.dogRoutePoints ?? [], start: summary.startDate), speedLimit: 18) : []
                let parts = dogParts.isEmpty
                    ? FootprintMap.segments(period.visiblePoints(cloud[summary.id]?.routePoints ?? local[summary.id]?.routePoints ?? [], start: summary.startDate))
                    : dogParts
                if !dogParts.isEmpty { collars += 1 }
                guard !parts.isEmpty else { continue }
                coverage.addWalk(parts)
                if count < 60 {
                    for part in parts {
                        let sampled = GeoMath.downsample(points: part, maxPoints: 180)
                        lines.append(CachedWalkPolyline(highlighted: count == 0, coords: sampled.map(\.mapDisplayCoordinate)))
                    }
                }
                count += 1
                if count.isMultiple(of: 8) { await Task.yield() }
            }
            guard !Task.isCancelled else { return }
            drawn = count
            collarCount = collars
            cells = coverage.cells
            cachedPolylines = lines.reversed()
            applyOverviewCamera()
        }
        .onChange(of: coverageMode) { applyOverviewCamera() }
        .sheet(isPresented: $showDates) {
            NavigationStack {
                Form {
                    if !singleDay { Toggle("指定时间", isOn: $chooseTime) }
                    DatePicker(singleDay ? "日期" : "开始", selection: $from, in: ...Date.now,
                               displayedComponents: !singleDay && chooseTime ? [.date, .hourAndMinute] : .date)
                    if !singleDay {
                        DatePicker("结束", selection: $through, in: ...Date.now,
                                   displayedComponents: chooseTime ? [.date, .hourAndMinute] : .date)
                        Text(chooseTime ? "只画所选时段内的定位点，包含结束分钟。" : "按散步开始日期筛选，包含首尾两天。").font(.caption)
                    }
                }
                .navigationTitle(singleDay ? "选择一天" : "选择日期范围")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showDates = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("查看") {
                            let a = min(from, through), b = max(from, through)
                            if singleDay { period = .day(from) }
                            else { period = chooseTime ? .minutes(a, b) : .range(a, b) }
                            showDates = false
                        }
                    }
                }
            }.presentationDetents([.medium])
        }
    }

    private var timeWindow: Bool {
        if case .minutes = period { return true }
        return false
    }

    private var periodTitle: String {
        switch period {
        case .latest: return recentDate.map { "最近一次 · " + ChineseFormat.shortMonthDay($0) } ?? "最近一次"
        case .day(let d): return ChineseFormat.shortMonthDay(d)
        case .recent(let n): return "近 \(n) 天"
        case .range(let a, let b): return "\(ChineseFormat.shortMonthDay(a)) – \(ChineseFormat.shortMonthDay(b))"
        case .minutes(let a, let b):
            let end = Calendar.current.isDate(a, inSameDayAs: b) ? ChineseFormat.timeOnly(b) : ChineseFormat.dateTime(b)
            return ChineseFormat.dateTime(a) + " – " + end
        case .all: return "全部日期"
        }
    }

    private var filters: some View {
        VStack(spacing: 10) {
            HStack {
                Menu {
                    Button("最近一次") { period = .latest }
                    Button("今天") { period = .day(.now) }
                    Button("近 7 天") { period = .recent(7) }
                    Button("近 30 天") { period = .recent(30) }
                    Button("自定义日期或时段…") {
                        if case .minutes(let a, let b) = period { from = a; through = b }
                        else if case .range(let a, let b) = period { from = a; through = b }
                        else {
                            from = Calendar.current.startOfDay(for: recentDate ?? .now)
                            through = min(Date.now, Calendar.current.date(byAdding: .day, value: 1, to: from)?.addingTimeInterval(-1) ?? .now)
                        }
                        chooseTime = timeWindow
                        singleDay = false
                        showDates = true
                    }
                    Button("全部日期") { period = .all }
                } label: {
                    Label(periodTitle, systemImage: "calendar.badge.clock")
                }
                Spacer()
                Menu {
                    Button("全部狗狗") { dogID = nil }
                    ForEach(dogs) { dog in Button(dog.name) { dogID = dog.id } }
                } label: {
                    Label(dogs.first { $0.id == dogID }?.name ?? "全部狗狗", systemImage: "pawprint.fill")
                }
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(palette.accent)
            HStack {
                Button {
                    if case .day(let date) = period { from = date } else { from = recentDate ?? .now }
                    singleDay = true
                    showDates = true
                } label: {
                    Label("选择单日", systemImage: "calendar")
                }.font(.subheadline.weight(.medium)).foregroundStyle(palette.accent)
                Spacer()
                Picker("图层", selection: $coverageMode) {
                    Text("路线").tag(false)
                    Text("活动范围").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 190)
            }
            Text(caption)
                .font(.caption).foregroundStyle(palette.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // At city scale a 25 m cell can be smaller than one pixel. Show the busiest
    // cell in each screen-sized bin, without adding overlapping visit counts.
    private var overviewCells: [FootprintCoverage.Cell] {
        let step = visibleMapWidth / 20
        guard step > 0 else { return [] }
        var seen = Set<String>()
        return cells.prefix(800).filter { cell in
            let point = MKMapPoint(cell.center.mapDisplayCoordinate)
            return seen.insert("\(Int(point.x / step)):\(Int(point.y / step))").inserted
        }
    }

    private var wideCoverage: Bool {
        guard coverageMode, let first = cells.first else { return false }
        return visibleMapWidth * MKMetersPerMapPointAtLatitude(first.center.latitude) > 3000
    }

    private var caption: String {
        if matches == 0 { return "这段时间没有散步记录，试试更换日期或狗狗。" }
        if drawn == 0 { return "\(matches) 次散步 · 没有足够的可靠定位点" }
        let source = collarCount == 0 ? "按遛狗人轨迹估算" : (collarCount == drawn ? "项圈实测" : "项圈实测 \(collarCount) 次，其余按遛狗人估算")
        if wideCoverage { return "\(matches) 次散步 · 常去区域，放大查看 25 米网格 · " + source }
        if coverageMode { return "\(matches) 次散步 · \(source)，约 25 米一格，颜色越深到访次数越多" + (cells.count > 800 ? "（显示最常去的 800 格）" : "") }
        let label = drawn > 60 ? "显示最近 60 条" : (drawn > 1 ? "深色为最近一次" : "已过滤低精度定位")
        return "\(matches) 次散步 · \(label) · \(source)"
    }

    /// 浏览足迹只使用常住地或历史轨迹，不为初始视角申请定位。
    private func applyDefaultCamera(animated: Bool) {
        clearSelection()
        let home = settings.homeCoordinate
        let recent = walks.lazy.compactMap { $0.geoBounds?.center }.first(where: \.isValid)
        guard let center = home?.isValid == true ? home : recent else { return }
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
        var coords = coverageMode ? cells.prefix(800).map { $0.center.mapDisplayCoordinate } : cachedPolylines.flatMap(\.coords)
        if coords.isEmpty { coords = cachedClusters.compactMap { $0.centroid?.mapDisplayCoordinate } }
        guard !coords.isEmpty else {
            applyDefaultCamera(animated: true)
            return
        }
        if coords.count == 1, let only = coords.first {
            withAnimation {
                camera = .region(MKCoordinateRegion(center: only, latitudinalMeters: 220, longitudinalMeters: 220))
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
                    latitudeDelta: max((maxLat - minLat) * 1.45, 0.0015),
                    longitudeDelta: max((maxLon - minLon) * 1.45, 0.0015)
                )
            ))
        }
    }

    // MARK: - 足迹地图模式

    private var footprintsContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                filters
                ZStack(alignment: .bottomTrailing) {
                    Map(position: $camera) {
                        if let nearbyCoordinate {
                            Annotation("上次定位", coordinate: nearbyCoordinate) {
                                Circle().fill(.blue).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                            }
                        }

                        if wideCoverage {
                            ForEach(overviewCells) { cell in
                                Annotation("常去区域", coordinate: cell.center.mapDisplayCoordinate) {
                                    Button {
                                        focus(on: cell.center.mapDisplayCoordinate, meters: 700)
                                    } label: {
                                        Circle().fill(palette.accent.opacity(min(1, 0.65 + 0.1 * Double(cell.visits))))
                                            .frame(width: 14, height: 14)
                                            .overlay(Circle().stroke(.white, lineWidth: 2))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("放大查看活动范围")
                                }.annotationTitles(.hidden)
                            }
                        } else if coverageMode {
                            ForEach(cells.prefix(800)) { cell in
                                MapCircle(center: cell.center.mapDisplayCoordinate, radius: 13)
                                    .foregroundStyle(palette.accent.opacity(min(0.88, 0.24 + 0.18 * Double(cell.visits))))
                            }
                        } else {
                            ForEach(cachedPolylines) { line in
                                MapPolyline(coordinates: line.coords)
                                    .stroke(palette.accent.opacity(line.highlighted ? 0.93 : 0.31),
                                            style: StrokeStyle(lineWidth: line.highlighted ? 3.5 : 2.5, lineCap: .round, lineJoin: .round))
                            }
                        }

                        if !wideCoverage, let home = settings.homeCoordinate, home.isValid {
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

                        ForEach(cachedClusters.filter { _ in drawn == 0 || selectedPlaceID != nil }) { place in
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
                    .onMapCameraChange(frequency: .onEnd) { visibleMapWidth = $0.rect.width }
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

                        if drawn > 0 || !cachedClusters.isEmpty {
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

                if timeWindow {
                    Text("仅显示时段内的可靠定位点，整次散步的地点和里程已隐藏。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                } else {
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
                                Text(matches == 0 ? "所选日期没有足迹" : "暂无可归类的地点")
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
