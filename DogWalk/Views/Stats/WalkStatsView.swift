import Charts
import DogWalkCore
import SwiftData
import SwiftUI

struct WalkStatsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppSettingsStore.self) private var settings

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkEntity.startDate, order: .reverse) private var walks: [WalkEntity]
    @Query(sort: \LocalHealthWalkEntity.startDate, order: .reverse) private var localHealthWalks: [LocalHealthWalkEntity]
    @Query(sort: \WalkEventEntity.timestamp, order: .reverse) private var allEvents: [WalkEventEntity]

    @State private var period: StatsPeriod = .week
    @State private var chosenScope: DogRecordScope?

    private var filterDogID: UUID? {
        if let chosenScope {
            guard let id = chosenScope.dogID else { return nil }
            if dogs.contains(where: { $0.id == id }) { return id }
        }
        return dogs.first { $0.id == settings.selectedDogID }?.id ?? dogs.first?.id
    }

    // 单犬且全部记录都属于它时，无需展示筛选器。
    private var needsDogFilter: Bool {
        guard let dog = dogs.first else { return false }
        return dogs.count > 1 || walks.contains { !$0.dogIDs.contains(dog.id) }
            || localHealthWalks.contains { !$0.dogIDs.contains(dog.id) }
            || allEvents.contains { $0.dogID != dog.id }
    }
    @State private var cachedReport: WalkAnalyticsReport = WalkAnalyticsEngine.buildReport(
        walks: [],
        events: [],
        dogID: nil,
        period: .week
    )

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var refreshKey: String {
        var changes = Hasher()
        for walk in walks { changes.combine(walk.id); changes.combine(walk.updatedAt) }
        let latestWalk = changes.finalize()
        let latestLocal = localHealthWalks.first?.updatedAt.timeIntervalSince1970 ?? 0
        let latestEvent = allEvents.first?.id.uuidString ?? "none"
        return "\(period.rawValue)-\(filterDogID?.uuidString ?? "all")-\(walks.count)-\(latestWalk)-\(localHealthWalks.count)-\(latestLocal)-\(allEvents.count)-\(latestEvent)-\(dogs.count)"
    }

    private var chartAxisStrideDays: Int {
        switch period {
        case .week: return 1
        case .month: return 6
        case .all: return 3
        }
    }

    var body: some View {
        let report = cachedReport
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    Picker("时间范围", selection: $period) {
                        ForEach(StatsPeriod.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)

                    if needsDogFilter {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                filterChip(title: "全部记录", selected: filterDogID == nil) { chosenScope = DogRecordScope(nil) }
                                ForEach(dogs) { dog in
                                    filterChip(title: dog.name, selected: filterDogID == dog.id) { chosenScope = DogRecordScope(dog.id) }
                                }
                            }
                        }
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    statTile("累计遛狗", "\(report.totalWalks) 次", detail: "覆盖 \(report.activeDaysCount) 个外出日", icon: "figure.walk")
                    statTile("总时长", ChineseFormat.duration(TimeInterval(report.totalActiveSeconds)), detail: "均次 \(report.averageWalkMinutes) 分钟", icon: "clock.fill")
                    statTile("主人里程", ChineseFormat.distance(report.totalDistanceMeters), detail: "单次最长 \(ChineseFormat.distance(report.longestWalkMeters))", icon: "map.fill")
                    statTile("排泄记录", "尿\(report.totalPees) · 便\(report.totalPoops)", detail: "含在家/阳台独立记录", icon: "leaf.fill")
                }

                if report.collar.sessions > 0 || report.collar.partial > 0 {
                    collarCard(report.collar)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(period == .all ? "近 14 天每日遛狗时长（分钟）" : "每日遛狗时长（分钟）")
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        Text("无连胜焦虑，按自己的节奏走")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }

                    Chart(report.dailyBuckets) { bucket in
                        BarMark(
                            x: .value("日期", bucket.date, unit: .day),
                            y: .value("分钟", bucket.activeMinutes)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [palette.accent, palette.secondaryAccent],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .cornerRadius(6)
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: report.dailyBuckets.map(\.activeMinutes))
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: chartAxisStrideDays)) { value in
                            AxisValueLabel {
                                if let d = value.as(Date.self) {
                                    Text(ChineseFormat.shortMonthDay(d))
                                        .font(.caption2)
                                }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let m = value.as(Int.self) {
                                    Text("\(m)分").font(.caption2)
                                }
                            }
                        }
                    }
                    .frame(height: 190)
                }
                .warmCard(palette)

                VStack(alignment: .leading, spacing: 10) {
                    Text("便便性状分布（1–7 评分）")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)

                    if report.stoolDistribution.isEmpty {
                        Text("该时间段内暂无带性状评分的便便记录。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        let maxCount = max(1, report.stoolDistribution.map(\.count).max() ?? 1)
                        ForEach(report.stoolDistribution) { item in
                            HStack(spacing: 10) {
                                Text(item.label)
                                    .font(.caption)
                                    .frame(width: 96, alignment: .leading)
                                    .foregroundStyle(palette.primaryText)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(item.score == 2 || item.score == 3 ? palette.accent : (item.score >= 5 ? Color.orange : Color.brown))
                                        .frame(width: max(12, geo.size.width * CGFloat(item.count) / CGFloat(maxCount)))
                                }
                                .frame(height: 12)
                                Text("\(item.count) 次")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 36, alignment: .trailing)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(item.label)：\(item.count) 次")
                        }
                    }
                }
                .warmCard(palette)
            }
            .padding(16)
        }
        .dogWalkCanvas(palette)
        .navigationTitle("统计与里程碑")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refreshKey) {
            cachedReport = WalkAnalyticsEngine.buildReport(
                walks: walks.map { $0.activitySummary() } + localHealthWalks.map { $0.toSummaryDTO() },
                events: allEvents.map { $0.toDTO() },
                dogID: filterDogID,
                period: period
            )
        }
    }

    private func collarCard(_ data: CollarTotals) -> some View {
        let states: [(String, Int, Color)] = [
            ("静止", data.rest, .gray), ("步行", data.walk, .teal), ("跑动", data.run, .orange),
            ("冲刺", data.sprint, .red), ("晃动", data.shake, .purple)
        ]
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("狗狗活动", systemImage: "pawprint.fill").font(.headline)
                Spacer()
                Text("项圈记录 \(data.sessions) 次").font(.caption).foregroundStyle(.secondary)
            }
            if data.sessions > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 28) { collarNumbers(data) }
                    VStack(alignment: .leading, spacing: 8) { collarNumbers(data) }
                }
                if data.recorded > 0 {
                    GeometryReader { geo in
                        HStack(spacing: 0) {
                            ForEach(states.indices, id: \.self) { i in
                                Rectangle().fill(states[i].2)
                                    .frame(width: geo.size.width * CGFloat(states[i].1) / CGFloat(data.recorded))
                            }
                        }
                    }.frame(height: 10).clipShape(Capsule())
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                        ForEach(states.indices, id: \.self) { i in
                            HStack {
                                Circle().fill(states[i].2).frame(width: 7, height: 7)
                                Text(states[i].0)
                                Spacer()
                                Text(ChineseFormat.duration(Double(states[i].1))).monospacedDigit()
                            }
                        }
                    }.font(.caption)
                }
                Divider()
                HStack {
                    Text("冲刺 \(data.bursts) 次")
                    Spacer()
                    if data.topSpeed > 0 { Text(String(format: "定位峰值 %.1f km/h", data.topSpeed)) }
                }.font(.subheadline)
                if data.measuredIntensity > 0 {
                    Text("较强活动 \(ChineseFormat.duration(Double(data.intense))) · 含步幅估距 \(data.estimated) 次")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if data.missingSeconds > 0 { Text("采样中断 \(data.missingSeconds) 秒").font(.caption) }
            }
            if data.partial > 0 {
                Text("\(data.partial) 次缺少完整项圈数据，未计入以上合计。").font(.caption).foregroundStyle(.secondary)
            }
        }.warmCard(palette, padding: 16)
    }

    @ViewBuilder private func collarNumbers(_ data: CollarTotals) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("狗狗里程").font(.caption).foregroundStyle(.secondary)
            Text(ChineseFormat.distance(data.meters)).font(.title2.bold().monospacedDigit())
        }
        VStack(alignment: .leading, spacing: 3) {
            Text("估计步数 · \(data.measuredSteps) 次").font(.caption).foregroundStyle(.secondary)
            Text(data.measuredSteps > 0 ? data.steps.formatted() : "暂无").font(.title2.bold().monospacedDigit())
        }
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? palette.accent : palette.card, in: Capsule())
                .foregroundStyle(selected ? palette.onAccent : palette.primaryText)
                .overlay(Capsule().stroke(palette.cardBorder, lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(WalkPressStyle())
    }

    private func statTile(_ title: String, _ value: String, detail: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .walkNumber(value)
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(palette.primaryText)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 14)
    }
}
