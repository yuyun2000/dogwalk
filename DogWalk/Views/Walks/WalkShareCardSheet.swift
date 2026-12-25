import DogWalkCore
import MapKit
import Observation
import SwiftData
import SwiftUI

/// 仅在用户允许展示具体位置时请求 Apple 地图。修改卡片统计项时复用同一张底图。
@MainActor @Observable
private final class ShareRouteMap {
    struct Request: Equatable {
        let route: [RoutePoint]
        let dark: Bool
    }

    struct Result {
        let request: Request
        let image: UIImage
        let points: [CGPoint]
        let id = UUID()
    }

    static let size = CGSize(width: 320, height: 220)
    private(set) var result: Result?
    private(set) var failed: Request?
    private var activeID: UUID?
    private var snapshotter: MKMapSnapshotter?
    private var timeout: Task<Void, Never>?

    func reset() {
        activeID = nil
        timeout?.cancel()
        timeout = nil
        snapshotter?.cancel()
        snapshotter = nil
        result = nil
        failed = nil
    }

    func load(_ request: Request?) {
        reset()
        guard let request, request.route.count >= 2 else { return }
        let coordinates = request.route.map(\.mapDisplayCoordinate)
        let options = MKMapSnapshotter.Options()
        options.size = Self.size
        options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        #if os(iOS)
        options.traitCollection = UITraitCollection { traits in
            traits.displayScale = 3
            traits.userInterfaceStyle = request.dark ? .dark : .light
        }
        #endif

        // 与详情页使用同一套国内坐标修正，按投影后的边界留出起终点和地图署名空间。
        let projected = coordinates.map { MKMapPoint($0) }
        let first = projected[0]
        let world = MKMapRect.world.width
        let xs = projected.map { first.x + ($0.x - first.x).remainder(dividingBy: world) }
        let ys = projected.map(\.y)
        let minX = xs.min() ?? first.x, maxX = xs.max() ?? first.x
        let minY = ys.min() ?? first.y, maxY = ys.max() ?? first.y
        let minimum = MKMapPointsPerMeterAtLatitude(coordinates[0].latitude) * 150
        let height = max(minimum, (maxY - minY) * 1.52, (maxX - minX) * 1.28 * Self.size.height / Self.size.width)
        let width = height * Self.size.width / Self.size.height
        options.mapRect = MKMapRect(
            x: (minX + maxX - width) / 2, y: (minY + maxY - height) / 2, width: width, height: height
        )

        let id = UUID()
        activeID = id
        let worker = MKMapSnapshotter(options: options)
        snapshotter = worker
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.complete(id: id, request: request, result: nil)
        }
        worker.start { [weak self] snapshot, _ in
            guard let self, self.activeID == id else { return }
            let result = snapshot.map { map in
                Result(request: request, image: map.image, points: coordinates.map { map.point(for: $0) })
            }
            self.complete(id: id, request: request, result: result)
        }
    }

    private func complete(id: UUID, request: Request, result: Result?) {
        guard activeID == id else { return }
        reset()
        guard let result, result.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            failed = request
            return
        }
        self.result = result
    }
}

/// 预览与分享始终使用同一张 1080 × 1440 位图。
struct WalkShareCardSheet: View {
    enum CardTheme: String, CaseIterable, Identifiable {
        case warmPaper = "暖阳"
        case oatLatte = "奶咖"
        case ultraDark = "星夜"
        case photo = "照片"

        var id: String { rawValue }
        var isDark: Bool { self == .ultraDark || self == .photo }
    }

    private enum Field: String, CaseIterable, Identifiable {
        case dog = "狗狗名字"
        case date = "日期"
        case route = "路线"
        case duration = "时长"
        case distance = "距离"
        case pace = "平均配速"
        case pee = "尿尿"
        case poop = "便便"
        case water = "喝水"
        case social = "社会化"
        case note = "备注"

        var id: String { rawValue }
    }

    private struct Stat: Equatable, Identifiable {
        let field: Field
        let value: String
        var id: Field { field }
    }

    let walk: WalkEntity
    let events: [WalkEventEntity]
    let dogs: [DogEntity]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var cardTheme: CardTheme = .warmPaper
    @State private var hideExactLocation: Bool = {
        #if DEBUG
        if DogWalkModelContainer.isStoreDemoMode, StoreDemoFixtureLoader.requestedScreen == "shareCard",
           ProcessInfo.processInfo.arguments.contains("--demo-share-map") { return false }
        #endif
        return true
    }()
    @State private var selected: Set<Field> = [.dog, .date, .route, .duration, .distance]
    @State private var map = ShareRouteMap()
    @State private var renderedCard: (input: CardInput, image: UIImage?)?

    /// 未选中的文字与统计不进入渲染输入。隐藏时也不保留地名、城市或底图请求。
    private struct CardInput: Equatable {
        let theme: CardTheme
        let name: String?
        let date: String?
        let note: String?
        let photo: Data?
        let location: String?
        let silhouette: [RoutePoint]
        let mapRequest: ShareRouteMap.Request?
        let mapID: UUID?
        let metrics: [Stat]
        let observations: [Stat]
    }

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var coverPhotoData: Data? {
        MediaPhotoStore.firstPhotoData(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context)
            ?? walk.inlinePhotoDatas.first
            ?? dogs.first { walk.dogIDs.contains($0.id) }?.avatarData
    }

    private var dogNames: String {
        dogs.filter { walk.dogIDs.contains($0.id) }.map(\.name).joined(separator: " & ")
    }

    private var trimmedNote: String {
        walk.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var place: String? {
        [walk.displayPlace, walk.cityName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private var route: [RoutePoint] {
        let points = walk.routePoints.filter { abs($0.latitude) < 85 && abs($0.longitude) <= 180 }
        guard let first = points.first, points.contains(where: {
            $0.latitude != first.latitude || $0.longitude != first.longitude
        }) else { return [] }
        return points
    }

    private var eventCounts: [Field: Int] {
        var counts: [Field: Int] = [:]
        for event in events where event.walkID == walk.id {
            switch event.type {
            case .pee: counts[.pee, default: 0] += 1
            case .poop: counts[.poop, default: 0] += 1
            case .social: counts[.social, default: 0] += 1
            case .note:
                // iPhone 和手表历史记录使用不同的打点文字，不推测其他自由备注。
                if let text = event.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                   text == "喝水" || text == "中途喝水" {
                    counts[.water, default: 0] += 1
                }
            case .photo: break
            }
        }
        return counts
    }

    private var metrics: [Stat] {
        let seconds = TimeInterval(walk.activeSeconds)
        let meters = walk.distanceMeters
        var items: [Stat] = []
        if seconds > 0 { items.append(Stat(field: .duration, value: ChineseFormat.duration(seconds))) }
        if meters > 0 && meters.isFinite {
            items.append(Stat(field: .distance, value: ChineseFormat.distance(meters)))
            let pace = ChineseFormat.pace(distanceMeters: meters, durationSeconds: seconds)
            if pace != "—" { items.append(Stat(field: .pace, value: pace)) }
        }
        return items
    }

    private func cardInput(route: [RoutePoint], counts: [Field: Int]) -> CardInput {
        let showRoute = selected.contains(.route) && !route.isEmpty
        let request = showRoute && !hideExactLocation
            ? ShareRouteMap.Request(route: GeoMath.downsample(points: route, maxPoints: 2500), dark: cardTheme.isDark)
            : nil
        let silhouette = showRoute && hideExactLocation ? sanitizedRoutePoints(route) : []
        let names = dogNames
        return CardInput(
            theme: cardTheme,
            name: selected.contains(.dog) && !names.isEmpty ? names : nil,
            date: selected.contains(.date) ? ChineseFormat.fullDate(walk.startDate) : nil,
            note: selected.contains(.note) && !trimmedNote.isEmpty ? trimmedNote : nil,
            photo: cardTheme == .photo ? coverPhotoData : nil,
            location: hideExactLocation ? nil : place,
            silhouette: GeoMath.downsample(points: silhouette, maxPoints: 2500),
            mapRequest: request,
            mapID: map.result?.request == request ? map.result?.id : nil,
            metrics: metrics.filter { selected.contains($0.field) },
            observations: Field.allCases.compactMap { field in
                guard selected.contains(field), let count = counts[field] else { return nil }
                return Stat(field: field, value: "\(count)")
            }
        )
    }

    private func sanitizedRoutePoints(_ raw: [RoutePoint]) -> [RoutePoint] {
        var working = raw
        if let home = settings.homeCoordinate, home.isValid {
            let privacy = AgentPrivacySettings(
                mode: .homeRadius,
                homeCenter: home,
                homeRadiusMeters: max(200, settings.agentPrivacy.homeRadiusMeters),
                includeRoutes: true
            )
            var summary = walk.toSummaryDTO()
            summary.points = raw
            working = PrivacyRedactor.redact(walk: summary, settings: privacy).points
        }
        return Self.trimEndpoints(points: working, minDistanceMeters: 150, minFraction: 0.15)
    }

    private static func trimEndpoints(points: [RoutePoint], minDistanceMeters: Double, minFraction: Double) -> [RoutePoint] {
        guard points.count >= 6 else { return [] }

        var startIdx = 0
        var accStart = 0.0
        let minCountTrim = max(1, Int((Double(points.count) * minFraction).rounded(.up)))
        while startIdx + 1 < points.count && (accStart < minDistanceMeters || startIdx < minCountTrim) {
            let a = GeoCoordinate(latitude: points[startIdx].latitude, longitude: points[startIdx].longitude)
            let b = GeoCoordinate(latitude: points[startIdx + 1].latitude, longitude: points[startIdx + 1].longitude)
            accStart += GeoMath.distanceMeters(from: a, to: b)
            startIdx += 1
        }

        var endIdx = points.count - 1
        var accEnd = 0.0
        while endIdx - 1 > startIdx && (accEnd < minDistanceMeters || (points.count - 1 - endIdx) < minCountTrim) {
            let a = GeoCoordinate(latitude: points[endIdx].latitude, longitude: points[endIdx].longitude)
            let b = GeoCoordinate(latitude: points[endIdx - 1].latitude, longitude: points[endIdx - 1].longitude)
            accEnd += GeoMath.distanceMeters(from: a, to: b)
            endIdx -= 1
        }

        guard endIdx - startIdx >= 1 else { return [] }
        return Array(points[startIdx...endIdx])
    }

    var body: some View {
        let points = route
        let counts = eventCounts
        let input = cardInput(route: points, counts: counts)
        let current = renderedCard?.input == input
        let image = current ? renderedCard?.image : nil
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    preview(input, image: image, renderFailed: current && image == nil)
                        .aspectRatio(3.0 / 4.0, contentMode: .fit)
                        .frame(maxWidth: 294)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                        .padding(.top, 4)

                    VStack(alignment: .leading, spacing: 14) {
                        Picker("卡片风格", selection: $cardTheme) {
                            ForEach(CardTheme.allCases) { theme in
                                Text(theme.rawValue).tag(theme)
                            }
                        }
                        .pickerStyle(.segmented)

                        if !points.isEmpty || place != nil {
                            Toggle(isOn: $hideExactLocation) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("隐藏具体地点和起终点")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.primaryText)
                                    Text(privacyCaption(input, hasRoute: !points.isEmpty))
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                            .disabled((points.isEmpty || !selected.contains(.route)) && place == nil)
                        } else {
                            Text("这次没有地点或路线，可分享其他内容。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Divider()
                        fieldChoices(counts: counts, hasRoute: !points.isEmpty)
                        if input.note != nil || input.photo != nil {
                            Text("请检查照片和备注中是否有地址、姓名等隐私信息。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        } else if cardTheme == .photo {
                            Text("还没有照片。添加散步照片或狗狗头像后即可使用照片背景。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .warmCard(palette, padding: 16)
                }
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Group {
                    if let image {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview("带狗去 · 散步日记", image: Image(uiImage: image))
                        ) { shareLabel }
                        .id(input.mapID)
                    } else {
                        shareLabel.opacity(0.45).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.regularMaterial)
            }
            .tint(palette.accent)
            .dogWalkCanvas(palette)
            .navigationTitle("分享卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onChange(of: input.mapRequest, initial: true) { _, request in
                map.load(request)
            }
            .onDisappear {
                map.reset()
                renderedCard = nil
            }
            .task(id: input) {
                guard !Task.isCancelled else { return }
                renderCardImage(for: input)
            }
        }
    }

    private var shareLabel: some View {
        Label("保存或分享", systemImage: "square.and.arrow.up")
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(palette.onAccent)
    }

    @ViewBuilder
    private func preview(_ input: CardInput, image: UIImage?, renderFailed: Bool) -> some View {
        ZStack {
            palette.card
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("散步日记预览，\(input.mapRequest == nil ? "无地图" : "包含真实地图")")
            } else if let request = input.mapRequest, map.failed == request {
                VStack(spacing: 12) {
                    Image(systemName: "map")
                        .font(.largeTitle)
                        .foregroundStyle(palette.secondaryText)
                    Text("地图暂时无法载入").foregroundStyle(palette.primaryText)
                    Button("重新加载") { map.load(request) }.buttonStyle(.borderedProminent)
                    Button("改为隐藏地点") { hideExactLocation = true }
                }
            } else if renderFailed {
                Button("生成失败，点此重试") { renderCardImage(for: input) }
            } else {
                ProgressView(input.mapRequest == nil ? "正在生成卡片" : "正在加载 Apple 地图")
            }
        }
    }

    private func privacyCaption(_ input: CardInput, hasRoute: Bool) -> String {
        if input.mapRequest != nil { return "将显示真实地图、完整路线和起终点。请确认分享范围。" }
        if !hideExactLocation && input.location != nil { return "将显示地点名称，不显示地图。" }
        if !hasRoute { return "这次没有有效路线，地点已隐藏。" }
        if !selected.contains(.route) { return "未选择路线，卡片不显示地图。" }
        return input.silhouette.isEmpty ? "路线较短，隐藏地点后不展示路线。" : "仅显示裁剪后的轮廓，不显示地图和地名。"
    }

    private func fieldChoices(counts: [Field: Int], hasRoute: Bool) -> some View {
        let available = Field.allCases.filter { field in
            switch field {
            case .dog: !dogNames.isEmpty
            case .date: true
            case .route: hasRoute
            case .note: !trimmedNote.isEmpty
            case .duration, .distance, .pace: metrics.contains { $0.field == field }
            default: counts[field] != nil
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("分享内容")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 176 : 94), spacing: 8)], spacing: 8) {
                ForEach(available) { field in
                    let enabled = selected.contains(field)
                    let title = field.rawValue + (counts[field].map { " \($0)" } ?? "")
                    Button {
                        if enabled { selected.remove(field) } else { selected.insert(field) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                            Text(title)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(enabled ? palette.onAccent : palette.primaryText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(enabled ? palette.accent : palette.innerChip,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityValue(enabled ? "已包含" : "未包含")
                    .accessibilityAddTraits(enabled ? .isSelected : [])
                }
            }
        }
    }

    private func shareCardCanvas(for input: CardInput, mapImage: ShareRouteMap.Result?) -> some View {
        let isDark = input.theme.isDark
        let fg: Color = isDark ? .white : Color(hex: "#26211B")!
        let subFg: Color = isDark ? .white.opacity(0.84) : Color(hex: "#6B6155")!
        let accent: Color = {
            switch input.theme {
            case .warmPaper: Color(hex: "#197550")!
            case .oatLatte: Color(hex: "#7D5B42")!
            case .ultraDark: Color(hex: "#FF8247")!
            case .photo: Color(hex: "#FFC477")!
            }
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("带狗去", systemImage: "pawprint.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                Spacer()
                if let date = input.date {
                    Text(date).font(.caption.weight(.medium)).foregroundStyle(subFg)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(input.name.map { "和\($0)一起散步" } ?? "散步日记")
                    .font(.title2.bold())
                    .foregroundStyle(fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                if input.location != nil || mapImage != nil {
                    HStack {
                        if let location = input.location {
                            Label(location, systemImage: "mappin")
                                .lineLimit(1)
                        }
                        Spacer()
                        if mapImage != nil { Text("Apple 地图").fixedSize() }
                    }
                    .font(.caption)
                    .foregroundStyle(subFg)
                }
            }

            Spacer(minLength: 0)
            if let mapImage {
                mapCanvas(mapImage, accent: accent)
            } else if !input.silhouette.isEmpty {
                AbstractRouteSilhouetteView(points: input.silhouette, strokeColor: accent)
                    .frame(width: ShareRouteMap.size.width, height: ShareRouteMap.size.height)
                    .background(isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.58),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if input.photo == nil {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 84))
                    .foregroundStyle(accent.opacity(0.24))
                    .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)

            if !input.metrics.isEmpty {
                HStack(spacing: 8) {
                    ForEach(input.metrics) { metric in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(metric.field.rawValue).font(.caption).foregroundStyle(subFg)
                            Text(metric.value)
                                .font(.title3.bold().monospacedDigit())
                                .foregroundStyle(fg)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if !input.observations.isEmpty {
                HStack(spacing: 6) {
                    ForEach(input.observations) { item in
                        Text("\(item.field.rawValue) \(item.value)")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(fg)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.vertical, 6)
                            .frame(width: 75)
                            .background(fg.opacity(0.09), in: Capsule())
                    }
                }
            }
            if let note = input.note {
                Text(note).font(.caption).foregroundStyle(subFg).lineLimit(2)
            }
        }
        .padding(20)
        .frame(width: 360, height: 480)
        .background { cardBackgroundLayer(for: input) }
        .clipped()
    }

    private func mapCanvas(_ result: ShareRouteMap.Result, accent: Color) -> some View {
        let path = Path { line in line.addLines(result.points) }
        return ZStack(alignment: .topLeading) {
            Image(uiImage: result.image).resizable()
            path.stroke(.white.opacity(0.92), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            path.stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let start = result.points.first, let end = result.points.last {
                Circle().fill(.white).stroke(accent, lineWidth: 3)
                    .frame(width: 10, height: 10).position(start)
                Circle().fill(accent).stroke(.white, lineWidth: 2)
                    .frame(width: 12, height: 12).position(end)
            }
        }
        .frame(width: ShareRouteMap.size.width, height: ShareRouteMap.size.height)
        // 保留地图边缘的系统署名，圆角仅用于图片外的衬底。
        .padding(4)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(width: ShareRouteMap.size.width)
    }

    @ViewBuilder
    private func cardBackgroundLayer(for input: CardInput) -> some View {
        switch input.theme {
        case .warmPaper:
            LinearGradient(colors: [Color(hex: "#FBF7EF")!, Color(hex: "#F2E9DA")!], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .oatLatte:
            LinearGradient(colors: [Color(hex: "#FAF3EB")!, Color(hex: "#EFE2D4")!], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .ultraDark:
            LinearGradient(colors: [Color(hex: "#191E28")!, Color(hex: "#0D1016")!], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .photo:
            if let data = input.photo, let uiImg = UIImage(data: data) {
                GeometryReader { geo in
                    Image(uiImage: uiImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .overlay(
                            LinearGradient(
                                colors: [.black.opacity(0.52), .black.opacity(0.30), .black.opacity(0.80)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            } else {
                LinearGradient(colors: [Color(hex: "#205B45")!, Color(hex: "#11362A")!], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    @MainActor
    private func renderCardImage(for input: CardInput) {
        guard input == cardInput(route: route, counts: eventCounts) else { return }
        let base = map.result
        if let request = input.mapRequest {
            guard let base, base.request == request, base.id == input.mapID else {
                renderedCard = nil
                return
            }
        }
        let renderer = ImageRenderer(
            content: shareCardCanvas(for: input, mapImage: input.mapRequest == nil ? nil : base)
                .environment(\.locale, ChineseFormat.locale)
                .environment(\.dynamicTypeSize, .large)
        )
        renderer.scale = 3.0
        let image = renderer.uiImage
        renderedCard = (input, image)
        #if DEBUG
        if DogWalkModelContainer.isStoreDemoMode, StoreDemoFixtureLoader.requestedScreen == "shareCard" {
            try? image?.pngData()?.write(to: URL.documentsDirectory.appendingPathComponent("preview.png"), options: .atomic)
        }
        #endif
    }
}

private struct AbstractRouteSilhouetteView: View {
    let points: [RoutePoint]
    let strokeColor: Color

    var body: some View {
        GeometryReader { geo in
            let lats = points.map(\.latitude)
            let lons = points.map(\.longitude)
            let minLat = lats.min() ?? 0
            let maxLat = lats.max() ?? 0
            let minLon = lons.min() ?? 0
            let maxLon = lons.max() ?? 0
            let midLat = (minLat + maxLat) / 2
            let cosLat = max(0.2, cos(midLat * .pi / 180.0))

            let spanLat = max(maxLat - minLat, 0.0003)
            let spanLonScaled = max((maxLon - minLon) * cosLat, 0.0003)
            let inset: CGFloat = 14
            let w = max(1, geo.size.width - inset * 2)
            let h = max(1, geo.size.height - inset * 2)
            let scale = min(w / spanLonScaled, h / spanLat)
            let xPad = (geo.size.width - spanLonScaled * scale) / 2
            let yPad = (geo.size.height - spanLat * scale) / 2

            let cgPoints: [CGPoint] = points.map { p in
                CGPoint(
                    x: xPad + (p.longitude - minLon) * cosLat * scale,
                    y: yPad + (maxLat - p.latitude) * scale
                )
            }

            Path { path in
                guard let first = cgPoints.first else { return }
                path.move(to: first)
                for pt in cgPoints.dropFirst() {
                    path.addLine(to: pt)
                }
            }
            .stroke(strokeColor, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
    }
}
