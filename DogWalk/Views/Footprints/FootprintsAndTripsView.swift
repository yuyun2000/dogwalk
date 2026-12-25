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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var trails = TrailDrawing()
    @State private var selectedBand: FamiliarRoutes.Frequency?
    @State private var visibleDays = false
    // Keep the map on screen while the next set of overlays is being prepared.
    private var hasOverlay: Bool { !trails.groups.isEmpty || !explored.isEmpty }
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
    private enum Layer { case route, familiar, fog }
    @State private var layer = Layer.route
    private var coverageMode: Bool { layer != .route }
    @State private var visitDays: Set<Date> = []
    @State private var mostDays = 0
    private enum DateSheet: String, Identifiable {
        case day, range
        var id: String { rawValue }
    }
    @State private var dateSheet: DateSheet?
    @State private var chooseTime = false
    @State private var from = Date.now
    @State private var through = Date.now
    @State private var explored: [FogTile] = []
    @State private var expandedLatest = false
    @State private var fogFocus: FogFocus?
    @State private var fogRevision = 0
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
        "\(settings.homeLatitude ?? 999)-\(settings.homeLongitude ?? 999)-\(settings.homeLabel)"
    }

    private var refreshKey: String {
        var hash = Hasher()
        hash.combine(legacyLeash)
        for w in walks { hash.combine(w.id); hash.combine(w.updatedAt) }
        for w in localHealthWalks { hash.combine(w.id); hash.combine(w.updatedAt) }
        hash.combine(period)
        hash.combine(layer)
        hash.combine(dogID)
        return "\(hash.finalize())-\(trips.count)-\(trips.first?.updatedAt.timeIntervalSince1970 ?? 0)-\(homeCoordKey)-\(settings.tripDistanceThresholdKm)"
    }

    @AppStorage("collar.leashMeters") private var legacyLeash = 0.0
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
            .padding(.vertical, 6)

            if mode == .footprints {
                footprintsContent
            } else {
                tripsContent
            }
        }
        .dogWalkCanvas(palette)
        .navigationTitle("足迹与旅行")
        .navigationBarTitleDisplayMode(.inline)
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
        .task(id: refreshKey) {
            // 地图和统计可展示本机健康补录，写入同步库的旅行不能引用这些记录。
            let tripWalks = walks.filter { $0.source != .healthKit }.map { $0.toSummaryDTO() }
            let summaries = period.select(tripWalks + localHealthWalks.map { $0.toSummaryDTO() }, dogID: dogID)
            matches = summaries.count
            recentDate = summaries.first?.startDate
            cachedClusters = timeWindow ? [] : PlaceClusterEngine.cluster(walks: summaries)
            cachedCityCount = Set(summaries.compactMap(\.cityName).filter { !$0.isEmpty }).count
            cachedDistanceMeters = summaries.filter { $0.source != .collar }.reduce(0.0) { $0 + $1.distanceMeters }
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
            var familiar = FamiliarRoutes()
            var count = 0
            var collars = 0
            for summary in summaries {
                guard !Task.isCancelled else { return }
                // With multiple dogs the legacy record cannot identify which one wore the collar.
                let canUseCollar = dogID == nil || (summary.dogActivity?.wearerID ?? (summary.dogIDs.count == 1 ? summary.dogIDs.first : nil)) == dogID
                let dogParts = canUseCollar ? FootprintMap.segments(period.visiblePoints(cloud[summary.id]?.dogMapRoute(legacyLeash: legacyLeash).points ?? [], start: summary.startDate), speedLimit: 18, gapSeconds: 6) : []
                let parts = dogParts.isEmpty
                    ? FootprintMap.segments(period.visiblePoints(cloud[summary.id]?.routePoints ?? local[summary.id]?.routePoints ?? [], start: summary.startDate))
                    : dogParts
                if !dogParts.isEmpty { collars += 1 }
                guard !parts.isEmpty else { continue }
                if layer == .familiar {
                    familiar.addWalk(parts, start: summary.startDate)
                } else if layer == .fog {
                    coverage.addWalk(parts)
                }
                if layer == .route && count < 60 {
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
            visitDays = familiar.days
            mostDays = familiar.mostVisitedDays
            selectedBand = nil
            trails = TrailDrawing(familiar.strokes)
            explored = coverage.cells.map(FogTile.init)
            fogRevision &+= 1
            cachedPolylines = lines.reversed()
            applyOverviewCamera()
        }
        #if DEBUG
        .task {
            guard DogWalkModelContainer.isStoreDemoMode else { return }
            if StoreDemoFixtureLoader.requestedScreen == "density" { layer = .fog }
            if StoreDemoFixtureLoader.requestedScreen == "fogDay" {
                period = .day(.now)
                layer = .fog
            }
            if StoreDemoFixtureLoader.requestedScreen == "calendar" { dateSheet = .day }
        }
        #endif
        .onChange(of: layer) { _, newLayer in
            selectedBand = nil
            if period == .latest || expandedLatest {
                expandedLatest = newLayer != .route
                period = newLayer == .route ? .latest : (newLayer == .familiar ? .recent(7) : .all)
            }
        }
        .onChange(of: period) { _, selection in
            if selection != (layer == .familiar ? .recent(7) : .all) { expandedLatest = false }
        }
        .sheet(item: $dateSheet) { choice in
            let singleDay = choice == .day
            NavigationStack {
                Group {
                    if singleDay {
                        ScrollView {
                            DatePicker("选择日期", selection: $from, in: ...Date.now, displayedComponents: .date)
                                .datePickerStyle(.graphical)
                                .padding(.horizontal, 16)
                                .onChange(of: from) { _, day in
                                    period = .day(day)
                                    dateSheet = nil
                                }
                        }
                    } else {
                        Form {
                            Toggle("指定时间", isOn: $chooseTime)
                            DatePicker("开始", selection: $from, in: ...Date.now,
                                       displayedComponents: chooseTime ? [.date, .hourAndMinute] : .date)
                            DatePicker("结束", selection: $through, in: ...Date.now,
                                       displayedComponents: chooseTime ? [.date, .hourAndMinute] : .date)
                            Text(chooseTime ? "包含结束分钟内的定位点。" : "按出发日期筛选，包含首尾两天。").font(.caption)
                        }
                    }
                }
                .navigationTitle(singleDay ? "选择一天" : "选择日期范围")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dateSheet = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("查看") {
                            let a = min(from, through), b = max(from, through)
                            if singleDay { period = .day(from) }
                            else { period = chooseTime ? .minutes(a, b) : .range(a, b) }
                            dateSheet = nil
                        }
                    }
                }
            }.presentationDetents([.height(490), .large]).presentationDragIndicator(.visible)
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

    private var selectedDay: Date {
        if case .day(let day) = period { return day }
        return recentDate ?? .now
    }

    private func stepDay(_ delta: Int) {
        if let day = Calendar.current.date(byAdding: .day, value: delta,
                                           to: Calendar.current.startOfDay(for: selectedDay)), day <= Date.now {
            period = .day(day)
        }
    }

    private var filters: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Menu {
                    Button("最近一次") { period = .latest }
                    Button("今天") { period = .day(.now) }
                    Button("近 7 天") { expandedLatest = false; period = .recent(7) }
                    Button("近 30 天") { period = .recent(30) }
                    Button("自定义日期或时段…") {
                        if case .minutes(let a, let b) = period { from = a; through = b }
                        else if case .range(let a, let b) = period { from = a; through = b }
                        else {
                            from = Calendar.current.startOfDay(for: selectedDay)
                            through = min(.now, Calendar.current.date(byAdding: .day, value: 1, to: from)?.addingTimeInterval(-1) ?? .now)
                        }
                        chooseTime = timeWindow
                        dateSheet = .range
                    }
                    Button("全部日期") { expandedLatest = false; period = .all }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        Text(periodTitle).multilineTextAlignment(.leading)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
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
            Picker("图层", selection: $layer) {
                Text("路线").tag(Layer.route)
                Text("常走路线").tag(Layer.familiar)
                Text("探索迷雾").tag(Layer.fog)
            }.pickerStyle(.segmented)
            if layer != .familiar {
                HStack(spacing: 0) {
                    Button { stepDay(-1) } label: { Image(systemName: "chevron.left").frame(width: 38, height: 40) }
                        .accessibilityLabel("前一天")
                    Button {
                        from = min(selectedDay, .now)
                        dateSheet = .day
                    } label: {
                        Label("日历", systemImage: "calendar").frame(height: 40)
                    }
                    Button { stepDay(1) } label: { Image(systemName: "chevron.right").frame(width: 38, height: 40) }
                        .disabled(Calendar.current.isDateInToday(selectedDay))
                        .accessibilityLabel("后一天")
                }.font(.subheadline.weight(.medium)).tint(palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if layer == .familiar && !trails.groups.isEmpty {
                familiarSummary
            } else {
                Text(caption)
                    .font(.caption).foregroundStyle(palette.secondaryText).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var familiarSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { visitHeadline }
                VStack(alignment: .leading) { visitHeadline }
            }
            if period == .recent(7) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                         count: typeSize.isAccessibilitySize ? 4 : 7), spacing: 6) {
                    ForEach(-6...0, id: \.self) { offset in
                        let day = Calendar.current.date(byAdding: .day, value: offset,
                                                        to: Calendar.current.startOfDay(for: .now)) ?? .now
                        let walked = visitDays.contains(day)
                        VStack(spacing: 5) {
                            Text(offset == 0 ? "今天" : day.formatted(.dateTime.weekday(.abbreviated)))
                                .font(.caption2.weight(offset == 0 ? .bold : .medium))
                            Image(systemName: walked ? "pawprint.fill" : "minus")
                                .font(.caption)
                                .foregroundStyle(walked ? palette.accent : palette.secondaryText.opacity(0.6))
                                .scaleEffect(visibleDays || !walked || reduceMotion ? 1 : 0.2)
                                .opacity(visibleDays || !walked || reduceMotion ? 1 : 0)
                                .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.28)
                                    .delay(0.045 * Double(offset + 6)), value: visibleDays)
                        }
                        .foregroundStyle(offset == 0 ? palette.accent : palette.secondaryText)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(palette.accent.opacity(offset == 0 ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 11))
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(walked ? "有轨迹" : "无轨迹")
                    }
                }
                .task(id: fogRevision) {
                    guard !reduceMotion else { visibleDays = true; return }
                    visibleDays = false
                    do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                    visibleDays = true
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var visitHeadline: some View {
        Text("\(visitDays.count) 天有足迹")
            .font(.system(.headline, design: .rounded, weight: .bold))
            .foregroundStyle(palette.primaryText).walkNumber(visitDays.count)
        Spacer(minLength: 4)
        Text("同一路段最多走了  \(mostDays) 天")
            .font(.subheadline).foregroundStyle(palette.secondaryText).walkNumber(mostDays)
    }

    private var familiarLegend: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                 count: typeSize >= .xxLarge ? 2 : max(1, trails.groups.count)), spacing: 6) {
            ForEach(trails.groups, id: \.frequency) { group in
                let band = group.frequency
                let selected = selectedBand == band
                let tint = Color(uiColor: band.tint(dark: colorScheme == .dark))
                Button {
                    selectedBand = selected ? nil : band
                } label: {
                    HStack(spacing: 5) {
                        Capsule().fill(tint).frame(width: 15, height: band.weight)
                        Text(band.title).font(.caption.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(palette.primaryText)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(selected ? tint.opacity(0.15) : palette.innerChip.opacity(0.55),
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(selected ? 0.55 : 0)))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selected)
                }
                .buttonStyle(WalkPressStyle())
                .disabled(trails.groups.count < 2)
                .accessibilityLabel(band.title + "的路段")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(trails.groups.count < 2 ? "" : (selected ? "再次轻点显示所有路段" : "轻点突出显示"))
            }
        }
    }

    private var caption: String {
        if matches == 0 { return "这段时间没有散步记录，试试更换日期或狗狗。" }
        if drawn == 0 { return "\(matches) 次散步 · 没有足够的可靠定位点" }
        let source = collarCount == 0 ? "按遛狗人轨迹估算" : (collarCount == drawn ? "项圈实测" : "项圈实测 \(collarCount) 次，其余按遛狗人估算")
        if layer == .familiar {
            if trails.groups.isEmpty { return "有效路段太短，试试扩大日期范围。" }
            return "\(drawn) 次散步 · \(source) · 同日往返算一天"
        }
        if coverageMode {
            return "\(drawn) 次散步 · \(source) · 越常去，雾越淡"
        }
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
        moveCamera(to: region, animated: animated)
    }

    private func moveCamera(to region: MKCoordinateRegion, animated: Bool = true) {
        if hasOverlay {
            fogFocus = FogFocus(region: region, animated: animated && !reduceMotion)
        } else if animated && !reduceMotion {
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
        var coords = cachedPolylines.flatMap(\.coords)
        if layer == .familiar { coords = trails.extents }
        if layer == .fog { coords = explored.map { $0.center.coordinate } }
        if coords.isEmpty { coords = cachedClusters.compactMap { $0.centroid?.mapDisplayCoordinate } }
        guard !coords.isEmpty else {
            applyDefaultCamera(animated: true)
            return
        }
        if coords.count == 1, let only = coords.first {
            moveCamera(to: MKCoordinateRegion(center: only, latitudinalMeters: 220, longitudinalMeters: 220))
            return
        }
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let minLat = lats.min() ?? 0
        let maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0
        let maxLon = lons.max() ?? 0
        moveCamera(to: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * (layer == .fog ? 1.85 : 1.45), coverageMode ? 0.003 : 0.0015),
                longitudeDelta: max((maxLon - minLon) * (layer == .fog ? 1.85 : 1.45), coverageMode ? 0.003 : 0.0015)
            )
        ))
    }

    // MARK: - 足迹地图模式

    private var routeMap: some View {
        Map(position: $camera) {
            if let nearbyCoordinate {
                Annotation("上次定位", coordinate: nearbyCoordinate) {
                    WalkMapBadge(symbol: "location.fill", tint: .blue)
                }
            }

            if !coverageMode {
                ForEach(cachedPolylines) { line in
                    if line.highlighted {
                        MapPolyline(coordinates: line.coords)
                            .stroke(colorScheme == .dark ? Color.black.opacity(0.72) : Color.white.opacity(0.88),
                                    style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round))
                    }
                    MapPolyline(coordinates: line.coords)
                        .stroke(palette.accent.opacity(line.highlighted ? 0.93 : 0.31),
                                style: StrokeStyle(lineWidth: line.highlighted ? 4 : 2.5, lineCap: .round, lineJoin: .round))
                }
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
                    .buttonStyle(WalkPressStyle())
                }
            }

            ForEach(cachedClusters.filter { _ in drawn == 0 || selectedPlaceID != nil }) { place in
                if let centroid = place.centroid {
                    let displayCoord = centroid.mapDisplayCoordinate
                    Annotation(place.title, coordinate: displayCoord) {
                        Button {
                            select(place)
                        } label: {
                            Label("\(place.visitCount)", systemImage: "mappin")
                                .font(.caption2.bold())
                                .foregroundStyle(selectedPlaceID == place.id ? .white : palette.onAccent)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(selectedPlaceID == place.id ? Color.orange : palette.accent, in: Capsule())
                                .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(WalkPressStyle())
                        .accessibilityLabel("\(place.title)，去过 \(place.visitCount) 次")
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .automatic))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
    }

    private var mapTools: some View {
        VStack(spacing: 0) {
            if settings.homeCoordinate != nil {
                Button { applyDefaultCamera(animated: true) } label: {
                    Image(systemName: "house.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("家附近")
                Divider().frame(width: 26)
            }
            Button(action: requestNearby) {
                Group {
                    if locating { ProgressView().controlSize(.small) }
                    else { Image(systemName: "location.fill") }
                }.frame(width: 44, height: 44)
            }.accessibilityLabel(locating ? "定位中" : "附近").disabled(locating)
            if drawn > 0 || !cachedClusters.isEmpty {
                Divider().frame(width: 26)
                Button { applyOverviewCamera() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("全景")
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(WalkPressStyle())
        .foregroundStyle(palette.primaryText)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.13), radius: 6, y: 2)
    }

    private var footprintsContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                filters
                ZStack(alignment: .bottomTrailing) {
                    if hasOverlay {
                        FogMap(tiles: explored, trails: trails, selection: selectedBand,
                               revision: fogRevision, dark: colorScheme == .dark, reduceMotion: reduceMotion,
                               focus: fogFocus, nearby: nearbyCoordinate,
                               selected: cachedClusters.first { $0.id == selectedPlaceID },
                               home: settings.homeCoordinate?.mapDisplayCoordinate, homeTitle: settings.homeLabel)
                            .transition(.identity)
                    } else {
                        routeMap.transition(.identity)
                    }

                    if layer == .fog && drawn > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "cloud.fog.fill").foregroundStyle(palette.accent)
                            Text("已探索 \(explored.count) 格").monospacedDigit()
                        }.font(.caption2).padding(9).background(.regularMaterial, in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12).padding(.bottom, 12)
                    }
                    mapTools
                        .padding(.trailing, 10)
                        .padding(.top, 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity)
                .frame(height: layer == .familiar ? 236 : 288)
                .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
                .transaction { $0.animation = nil }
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

                if layer == .familiar && !trails.groups.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        familiarLegend
                        Text(selectedBand == .new ? "所选时段里，只有最近一趟走过这些路段。" : caption)
                            .font(.caption).foregroundStyle(palette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selectedBand)
                    }
                    .padding(.top, -12)
                } else if layer == .fog && !explored.isEmpty {
                    Text("每格约 25 米见方，同一趟经过多次只计一次。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }
                if let locationMessage {
                    Text(locationMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                if let selected = cachedClusters.first(where: { $0.id == selectedPlaceID }) {
                    PlaceSocialRecap(place: selected, palette: palette, dogID: dogID)
                }

                if timeWindow {
                    Text("仅显示时段内的可靠定位点，整次散步的地点和里程已隐藏。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                } else {
                    HStack(spacing: 10) {
                        footprintMetric(title: "去过地点", value: "\(cachedClusters.count) 处", icon: "mappin.and.ellipse")
                        footprintMetric(title: "解锁城市", value: "\(cachedCityCount) 座", icon: "building.2")
                        footprintMetric(title: "主人里程", value: ChineseFormat.distance(cachedDistanceMeters), icon: "figure.walk")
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
                                .buttonStyle(WalkPressStyle())
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 7)
            .padding(.bottom, 16)
        }
    }

    private func footprintMetric(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
            Text(value).walkNumber(value)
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
                        .buttonStyle(WalkPressStyle())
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
                        .buttonStyle(WalkPressStyle())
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
    let dogID: UUID?
    @Query private var allEvents: [WalkEventEntity]
    @Query private var items: [SocialItemEntity]
    @Query private var dogs: [DogEntity]

    var body: some View {
        let socialEvents = allEvents.filter { $0.typeRaw == "social" && $0.walkID != nil }
        let nearby = PlaceClusterEngine.recentSocialEvents(for: place, events: socialEvents.map { $0.toDTO() }, dogID: dogID)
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

private extension FamiliarRoutes.Frequency {
    var title: String {
        switch self {
        case .once: "1 天"
        case .returning: "2–4 天"
        case .frequent: "5 天以上"
        case .new: "新路段"
        }
    }

    var weight: CGFloat {
        switch self {
        case .once: 3.5
        case .returning: 4.5
        case .frequent: 6
        case .new: 5
        }
    }

    func tint(dark: Bool) -> UIColor {
        switch self {
        case .once: dark ? UIColor(red: 0.60, green: 0.78, blue: 1, alpha: 1)
                         : UIColor(red: 0.29, green: 0.52, blue: 0.81, alpha: 1)
        case .returning: dark ? UIColor(red: 0.76, green: 0.64, blue: 1, alpha: 1)
                              : UIColor(red: 0.42, green: 0.31, blue: 0.81, alpha: 1)
        case .frequent: dark ? UIColor(red: 0.24, green: 0.91, blue: 0.71, alpha: 1)
                             : UIColor(red: 0.00, green: 0.51, blue: 0.40, alpha: 1)
        case .new: dark ? UIColor(red: 1, green: 0.73, blue: 0.27, alpha: 1)
                        : UIColor(red: 0.95, green: 0.40, blue: 0.04, alpha: 1)
        }
    }
}

private struct TrailDrawing {
    struct Group {
        let frequency: FamiliarRoutes.Frequency
        let line: MKMultiPolyline
        let border: MKMultiPolyline
    }
    var groups: [Group] = []
    var extents: [CLLocationCoordinate2D] = []

    init(_ strokes: [FamiliarRoutes.Stroke] = []) {
        var paths: [FamiliarRoutes.Frequency: [MKPolyline]] = [:]
        for stroke in strokes where stroke.points.count > 1 {
            let points = stroke.points.map(\.mapDisplayCoordinate)
            extents.append(contentsOf: points)
            let path = Self.rounded(points)
            paths[stroke.frequency, default: []].append(MKPolyline(coordinates: path, count: path.count))
        }
        for frequency in FamiliarRoutes.Frequency.allCases {
            guard let lines = paths[frequency] else { continue }
            groups.append(Group(frequency: frequency, line: MKMultiPolyline(lines), border: MKMultiPolyline(lines)))
        }
    }

    // Soften corners within an individual stroke. Keep the two ends and all
    // frequency boundaries fixed. Never alter GPS samples or bridge a gap.
    private static func rounded(_ points: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        guard points.count > 2 else { return points }
        var path = [points[0]]
        for index in 1..<(points.count - 1) {
            let a = points[index - 1], b = points[index], c = points[index + 1]
            for neighbor in [a, c] {
                path.append(CLLocationCoordinate2D(latitude: b.latitude + (neighbor.latitude - b.latitude) * 0.16,
                                                   longitude: b.longitude + (neighbor.longitude - b.longitude) * 0.16))
            }
        }
        path.append(points[points.count - 1])
        return path
    }
}

// Project once per filter. Fog is an isolated compositing layer so erasing it
// reveals the original map and never changes the recorded polyline.
private struct FogTile {
    let center: MKMapPoint
    let side: Double
    let visits: Int
    init(_ cell: FootprintCoverage.Cell) {
        center = MKMapPoint(cell.center.mapDisplayCoordinate)
        side = 25 * MKMapPointsPerMeterAtLatitude(cell.center.latitude)
        visits = cell.visits
    }
}

private struct FogFocus {
    let id = UUID()
    let region: MKCoordinateRegion
    let animated: Bool
}

// Keep fog inside MapKit. Its attribution, location pins and controls remain
// above the overlay, even when unexplored terrain reaches the bottom edge.
private struct FogMap: UIViewRepresentable {
    let tiles: [FogTile]
    let trails: TrailDrawing
    let selection: FamiliarRoutes.Frequency?
    let revision: Int
    let dark: Bool
    let reduceMotion: Bool
    let focus: FogFocus?
    let nearby: CLLocationCoordinate2D?
    let selected: PlaceCluster?
    let home: CLLocationCoordinate2D?
    let homeTitle: String

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var revision: Int?
        var focusID: UUID?
        var dark = false
        var selection: FamiliarRoutes.Frequency?
        var groups: [TrailDrawing.Group] = []
        var reveal: Task<Void, Never>?
        var ink = CAShapeLayer()
        var motionOff = false
        weak var homePin: MKPointAnnotation?

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let point = annotation as? MKPointAnnotation else { return nil }
            let home = point === homePin
            let pin = mapView.dequeueReusableAnnotationView(withIdentifier: "place") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: point, reuseIdentifier: "place")
            pin.annotation = point
            pin.glyphImage = UIImage(systemName: home ? "house.fill" : "mappin")
            pin.markerTintColor = home ? .systemTeal : .systemBlue
            pin.titleVisibility = .adaptive
            pin.animatesWhenAdded = !motionOff
            pin.displayPriority = home ? .defaultHigh : .required
            return pin
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let lines = overlay as? MKMultiPolyline, let group = groups.first(where: { $0.line === lines || $0.border === lines }) else {
                return FogRenderer(overlay: overlay)
            }
            let renderer = MKMultiPolylineRenderer(multiPolyline: lines)
            let border = group.border === lines
            renderer.lineCap = .round
            renderer.lineJoin = .round
            renderer.lineWidth = group.frequency.weight + (border ? 2.8 : 0)
            renderer.strokeColor = border ? (dark ? UIColor(white: 0.08, alpha: 0.92) : .white) : group.frequency.tint(dark: dark)
            renderer.alpha = selection == nil || group.frequency == selection ? 1 : 0.16
            return renderer
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if mapView.gestureRecognizers?.contains(where: { $0.state == .began || $0.state == .changed }) == true {
                reveal?.cancel()
            }
            ink.removeFromSuperlayer()
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { ink.removeFromSuperlayer() }

        func highlight(on map: MKMapView, after delay: Duration) {
            reveal?.cancel()
            ink.removeFromSuperlayer()
            guard !motionOff, !groups.isEmpty else { return }
            reveal = Task { [weak self, weak map] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, let map, map.window != nil, !self.motionOff else { return }
                let path = CGMutablePath()
                var budget = 1800
                for group in self.groups where self.selection == nil || group.frequency == self.selection {
                    for line in group.line.polylines where line.boundingMapRect.intersects(map.visibleMapRect) {
                        guard budget > 0 else { break }
                        for i in 0..<min(line.pointCount, budget) {
                            let p = map.convert(line.points()[i].coordinate, toPointTo: map)
                            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                        budget -= line.pointCount
                    }
                }
                guard !path.isEmpty else { return }
                let ink = CAShapeLayer()
                ink.frame = map.bounds
                ink.masksToBounds = true
                ink.path = path
                ink.fillColor = nil
                ink.strokeColor = UIColor.white.withAlphaComponent(0.92).cgColor
                ink.lineWidth = 2.4
                ink.lineCap = .round
                ink.lineJoin = .round
                ink.strokeStart = 1
                self.ink = ink
                map.layer.addSublayer(ink)
                let end = CABasicAnimation(keyPath: "strokeEnd")
                end.fromValue = 0
                end.toValue = 1
                end.duration = 0.75
                let start = CABasicAnimation(keyPath: "strokeStart")
                start.fromValue = 0
                start.toValue = 1
                start.duration = 0.75
                start.beginTime = 0.19
                start.fillMode = .backwards
                let sweep = CAAnimationGroup()
                sweep.animations = [end, start]
                sweep.duration = 0.94
                sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ink.add(sweep, forKey: "trail")
                try? await Task.sleep(for: .seconds(1))
                ink.removeFromSuperlayer()
            }
        }
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.reveal?.cancel()
        coordinator.ink.removeFromSuperlayer()
        map.delegate = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsScale = true
        let style = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        style.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = style
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let state = context.coordinator
        state.motionOff = reduceMotion
        if reduceMotion {
            map.layer.removeAnimation(forKey: "layerChange")
            state.reveal?.cancel()
            state.ink.removeFromSuperlayer()
        }
        if state.revision != revision || state.dark != dark {
            if !reduceMotion, state.revision != nil, state.groups.isEmpty != trails.groups.isEmpty {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.26
                map.layer.add(fade, forKey: "layerChange")
            }
            map.removeOverlays(map.overlays)
            state.groups = trails.groups
            state.selection = selection
            state.revision = revision
            state.dark = dark
            if !trails.groups.isEmpty {
                map.addOverlays(trails.groups.map(\.border) + trails.groups.map(\.line), level: .aboveRoads)
            } else {
                map.addOverlay(FogOverlay(tiles: tiles, dark: dark), level: .aboveLabels)
            }
            state.highlight(on: map, after: .milliseconds(550))
        } else if state.selection != selection {
            state.selection = selection
            for group in trails.groups {
                for overlay in [group.line, group.border] {
                    map.renderer(for: overlay)?.alpha = selection == nil || group.frequency == selection ? 1 : 0.16
                }
            }
            state.highlight(on: map, after: .milliseconds(60))
        }
        // Only a deliberate focus change should move a manually panned map.
        if let focus, state.focusID != focus.id {
            map.setRegion(focus.region, animated: state.focusID != nil && focus.animated && !reduceMotion)
            state.focusID = focus.id
            map.removeAnnotations(map.annotations.filter { $0 !== state.homePin })
            if let home, CLLocationCoordinate2DIsValid(home) {
                let marker = state.homePin ?? MKPointAnnotation()
                marker.coordinate = home
                marker.title = homeTitle.isEmpty ? "家" : homeTitle
                if state.homePin == nil {
                    state.homePin = marker
                    map.addAnnotation(marker)
                }
            } else if let marker = state.homePin {
                map.removeAnnotation(marker)
                state.homePin = nil
            }
            if let coordinate = nearby ?? selected?.centroid?.mapDisplayCoordinate {
                let marker = MKPointAnnotation()
                marker.coordinate = coordinate
                marker.title = selected?.title ?? "上次定位"
                map.addAnnotation(marker)
            }
        }
    }
}

private final class FogOverlay: NSObject, MKOverlay {
    let tiles: [FogTile]
    let dark: Bool
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world

    init(tiles: [FogTile], dark: Bool) {
        self.tiles = tiles
        self.dark = dark
    }
}

private final class FogRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let fog = overlay as? FogOverlay, zoomScale > 0 else { return }
        let bounds = rect(for: mapRect)
        let unit = 1 / zoomScale
        let visible = bounds.insetBy(dx: -22 * unit, dy: -22 * unit)
        let color = fog.dark ? CGColor(red: 0.14, green: 0.20, blue: 0.27, alpha: 0.92)
                             : CGColor(red: 0.66, green: 0.76, blue: 0.81, alpha: 0.92)
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(color)
        ctx.fill(bounds)
        ctx.setBlendMode(.destinationOut)
        // Use one compound path per feather band so adjacent cells never
        // compound each other's opacity. Include cells across renderer boundaries.
        var cells = [(CGRect, Int)]()
        for tile in fog.tiles {
            let center = point(for: tile.center)
            let side = max(12 * unit, tile.side + unit)
            let box = CGRect(x: center.x - side/2, y: center.y - side/2, width: side, height: side)
            if visible.intersects(box) { cells.append((box, tile.visits)) }
        }
        for (visits, alpha) in [(1, 0.79), (2, 0.58), (5, 1.0)] {
            var erased = 0.0
            for band in 1...10 {
                let t = Double(band) / 10
                let target = alpha * t * t * (3 - 2 * t)
                let expansion = (17 - t * 17) * unit
                let path = CGMutablePath()
                for (box, count) in cells where count >= visits {
                    let radius = min(box.width/2, 5 * unit) + expansion
                    path.addRoundedRect(in: box.insetBy(dx: -expansion, dy: -expansion),
                                        cornerWidth: radius, cornerHeight: radius)
                }
                if path.isEmpty { break }
                ctx.setFillColor(gray: 0, alpha: (target - erased) / (1 - erased))
                ctx.addPath(path)
                ctx.fillPath()
                erased = target
            }
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
