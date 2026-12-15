import DogWalkCore
import SwiftData
import SwiftUI

/// 3:4 散步日记分享卡片（支持一键「隐藏真实位置 / 抽象轨迹」，防朋友圈与小红书泄露住址）。
struct WalkShareCardSheet: View {
    enum CardTheme: String, CaseIterable, Identifiable {
        case warmPaper = "暖阳手账"
        case oatLatte = "燕麦奶咖"
        case ultraDark = "星夜 Ultra"
        case photo = "狗狗照片"

        var id: String { rawValue }
    }

    let walk: WalkEntity
    let events: [WalkEventEntity]
    let dogs: [DogEntity]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings

    @State private var cardTheme: CardTheme = .warmPaper
    @State private var hideExactLocation = true
    @State private var includeNote = false
    @State private var renderedCard: (input: CardInput, image: UIImage?)?

    /// 只有与当前隐私选项一致的图片才能预览或分享。
    private struct CardInput: Equatable {
        let theme: CardTheme
        let hideExactLocation: Bool
        let note: String?
        let walkID: UUID
        let updatedAt: Date
        let home: GeoCoordinate?
        let radius: Double
        let dogNames: String
        let photo: Data?
        let peeCount: Int
        let poopCount: Int
    }

    private var trimmedNote: String {
        walk.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var cardInput: CardInput {
        CardInput(
            theme: cardTheme,
            hideExactLocation: hideExactLocation,
            note: includeNote && !trimmedNote.isEmpty ? trimmedNote : nil,
            walkID: walk.id,
            updatedAt: walk.updatedAt,
            home: settings.homeCoordinate,
            radius: max(200, settings.agentPrivacy.homeRadiusMeters),
            dogNames: dogNames,
            photo: cardTheme == .photo ? coverPhotoData : nil,
            peeCount: events.filter { $0.type == .pee }.count,
            poopCount: events.filter { $0.type == .poop }.count
        )
    }

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var dogNames: String {
        let names = dogs.filter { walk.dogIDs.contains($0.id) }.map(\.name)
        return names.isEmpty ? "我的狗狗" : names.joined(separator: " & ")
    }

    private var coverPhotoData: Data? {
        MediaPhotoStore.firstPhotoData(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context)
            ?? walk.inlinePhotoDatas.first
            ?? dogs.first { walk.dogIDs.contains($0.id) }?.avatarData
    }

    /// 隐私裁切后的轨迹点：先裁家附近隐私区，再至少裁去起终点各 150m（或 15%），确保社交分享不暴露精确住址。
    private func sanitizedRoutePoints(for input: CardInput) -> [RoutePoint] {
        let raw = walk.routePoints
        guard raw.count >= 2 else { return [] }
        guard input.hideExactLocation else { return raw }

        var working = raw
        if let home = input.home, home.isValid {
            let privacy = AgentPrivacySettings(
                mode: .homeRadius,
                homeCenter: home,
                homeRadiusMeters: input.radius,
                includeRoutes: true
            )
            let redacted = PrivacyRedactor.redact(walk: walk.toDTO(), settings: privacy)
            working = redacted.points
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
        let input = cardInput
        let isCurrent = renderedCard?.input == input
        let image = isCurrent ? renderedCard?.image : nil
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 预览与分享使用同一张图片，避免不同布局显示额外文字。
                    Group {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .accessibilityLabel("散步日记预览")
                        } else if isCurrent {
                            Button("生成失败，点此重试") { renderCardImage(for: input) }
                        } else {
                            ProgressView("正在生成卡片")
                        }
                    }
                    .frame(width: 315, height: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
                    .padding(.top, 8)

                    VStack(spacing: 12) {
                        Picker("卡片底版", selection: $cardTheme) {
                            ForEach(CardTheme.allCases) { t in
                                Text(t.rawValue).tag(t)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle(isOn: $hideExactLocation) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("隐藏具体地点和起终点")
                                    .font(.subheadline.weight(.medium))
                                Text("仅显示城市和裁剪后的路线轮廓。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !trimmedNote.isEmpty {
                            Toggle(isOn: $includeNote) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("附上散步备注")
                                        .font(.subheadline.weight(.medium))
                                    Text("备注中的地址和姓名会原样显示。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .warmCard(palette, padding: 16)

                    if let image {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview("带狗去 · \(input.dogNames) 的散步日记", image: Image(uiImage: image))
                        ) {
                            Label("保存或分享 3:4 打卡卡片", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(palette.onAccent)
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("生成分享卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task(id: input) {
                guard !Task.isCancelled else { return }
                renderCardImage(for: input)
            }
        }
    }

    private func shareCardCanvas(for input: CardInput) -> some View {
        let isDark = (input.theme == .ultraDark || input.theme == .photo)
        let fg: Color = isDark ? .white : Color(hex: "#26211B")!
        let subFg: Color = isDark ? .white.opacity(0.78) : Color(hex: "#6B6155")!
        let accent: Color = {
            switch input.theme {
            case .warmPaper: Color(hex: "#27855B")!
            case .oatLatte: Color(hex: "#7D5B42")!
            case .ultraDark: Color(hex: "#FF6B2B")!
            case .photo: Color(hex: "#FF9F5A")!
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            // 顶部标题与日期
            HStack {
                Label("带狗去", systemImage: "pawprint.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)), in: Capsule())
                Spacer()
                Text(ChineseFormat.fullDate(walk.startDate))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(subFg)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("带 \(input.dogNames) 去散步")
                    .font(.title2.bold())
                    .foregroundStyle(fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(input.hideExactLocation
                     ? "\(walk.cityName ?? "户外小径") · 已开启位置隐私"
                     : (walk.placeName ?? walk.cityName ?? "户外散步"))
                    .font(.caption)
                    .foregroundStyle(subFg)
                    .lineLimit(1)
            }

            // 中间抽象轨迹艺术画布（先脱敏再归一化，无底图门牌）
            AbstractRouteSilhouetteView(
                points: sanitizedRoutePoints(for: input),
                strokeColor: accent,
                placeholderColor: subFg
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(14)
            .background((isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.68)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            // 底部核心数据
            HStack(spacing: 0) {
                cardStat(label: "时长", value: ChineseFormat.duration(TimeInterval(walk.activeSeconds)), fg: fg, sub: subFg)
                Spacer()
                cardStat(label: "距离", value: ChineseFormat.distance(walk.distanceMeters), fg: fg, sub: subFg)
                Spacer()
                cardStat(label: "排泄", value: "尿\(input.peeCount) · 便\(input.poopCount)", fg: fg, sub: subFg)
            }
            .padding(.horizontal, 4)

            if let note = input.note {
                Text("“\(note)”")
                    .font(.caption)
                    .foregroundStyle(subFg)
                    .lineLimit(2)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            cardBackgroundLayer(for: input)
        }
        .clipped()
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
                                colors: [.black.opacity(0.38), .black.opacity(0.20), .black.opacity(0.80)],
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

    private func cardStat(label: String, value: String, fg: Color, sub: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(sub)
            Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(fg)
        }
    }

    @MainActor
    private func renderCardImage(for input: CardInput) {
        guard input == cardInput else { return }
        let renderer = ImageRenderer(
            content: shareCardCanvas(for: input)
                .frame(width: 360, height: 480)
                .clipped()
                .environment(\.locale, ChineseFormat.locale)
        )
        renderer.scale = 3.0
        renderedCard = (input, renderer.uiImage)
    }
}

struct AbstractRouteSilhouetteView: View {
    let points: [RoutePoint]
    let strokeColor: Color
    let placeholderColor: Color

    var body: some View {
        GeometryReader { geo in
            if points.count >= 2 {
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
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "pawprint.fill")
                        .font(.largeTitle)
                        .foregroundStyle(strokeColor.opacity(0.55))
                    Text("轻松散步时光")
                        .font(.caption)
                        .foregroundStyle(placeholderColor)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
