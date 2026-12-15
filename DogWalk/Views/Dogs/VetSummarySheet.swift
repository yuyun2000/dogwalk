import Charts
import DogWalkCore
import SwiftData
import SwiftUI

/// 看兽医前一键导出近 14 天肠胃排泄、性状与体重一页摘要图（纯本机渲染，强制浅色白底确保清晰可打印）。
struct VetSummarySheet: View {
    let dog: DogEntity

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettingsStore.self) private var settings

    @Query(sort: \WalkEntity.startDate, order: .reverse) private var walks: [WalkEntity]
    @Query(sort: \LocalHealthWalkEntity.startDate, order: .reverse) private var localHealthWalks: [LocalHealthWalkEntity]
    @Query(sort: \WalkEventEntity.timestamp, order: .reverse) private var allEvents: [WalkEventEntity]
    @Query(sort: \WeightEntryEntity.date) private var allWeights: [WeightEntryEntity]

    @State private var renderedImage: UIImage?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var cutoff14Days: Date {
        ChineseFormat.calendar.date(byAdding: .day, value: -13, to: ChineseFormat.calendar.startOfDay(for: .now)) ?? .distantPast
    }

    private var recentWalks: [WalkRecordDTO] {
        let synced = walks.filter {
            DogRecordScope(dog.id).includes(walkDogIDs: $0.dogIDs) &&
            $0.startDate >= cutoff14Days
        }.map { $0.toSummaryDTO() }
        let local = localHealthWalks.filter {
            DogRecordScope(dog.id).includes(walkDogIDs: $0.dogIDs) &&
            $0.startDate >= cutoff14Days
        }.map { $0.toSummaryDTO() }
        return synced + local
    }

    private var recentPoops: [WalkEventEntity] {
        allEvents.filter {
            $0.type == .poop &&
            DogRecordScope(dog.id).includes(eventDogID: $0.dogID) &&
            $0.timestamp >= cutoff14Days
        }
    }

    private var recentPees: [WalkEventEntity] {
        allEvents.filter {
            $0.type == .pee &&
            DogRecordScope(dog.id).includes(eventDogID: $0.dogID) &&
            $0.timestamp >= cutoff14Days
        }
    }

    private var dogWeights: [WeightEntryEntity] {
        allWeights.filter { $0.dogID == dog.id }
    }

    private var softOrLiquidPoops: [WalkEventEntity] {
        recentPoops.filter { ($0.stoolScore ?? 0) >= 5 }
    }

    /// 展示最新 10 条便便，并额外补全任何在 14 天内但跌出前 10 条的偏软/稀便（≥5 分），确保兽医不错过关键异常！
    private var displayedPoops: [WalkEventEntity] {
        let top10 = Array(recentPoops.prefix(10))
        let top10IDs = Set(top10.map(\.id))
        let olderAbnormal = softOrLiquidPoops.filter { !top10IDs.contains($0.id) }
        return (top10 + olderAbnormal).sorted { $0.timestamp > $1.timestamp }
    }

    private var renderKey: String {
        "\(dog.id.uuidString)-\(recentWalks.count)-\(recentPoops.count)-\(recentPees.count)-\(dogWeights.count)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    reportSheetView
                        .background(Color.white)
                        .environment(\.colorScheme, .light)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)

                    if let renderedImage {
                        ShareLink(
                            item: Image(uiImage: renderedImage),
                            preview: SharePreview("\(dog.name) 近 14 天排泄与体重摘要", image: Image(uiImage: renderedImage))
                        ) {
                            Label("保存或发送给兽医", systemImage: "square.and.arrow.up")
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
            .navigationTitle("兽医就诊摘要（近 14 天）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task(id: renderKey) {
                renderImage()
            }
        }
    }

    private var reportSheetView: some View {
        let age = ExerciseGoalEngine.ageInfo(birthday: dog.birthday)
        let displayed = displayedPoops
        let omittedCount = max(0, recentPoops.count - displayed.count)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(dog.name) · 近 14 天日常与肠胃摘要")
                        .font(.headline.bold())
                        .foregroundStyle(.black)
                    Text([dog.breed.isEmpty ? nil : dog.breed, age?.displayText, "生成于 \(ChineseFormat.fullDate(.now))"]
                        .compactMap { $0 }
                        .joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.gray)
                }
                Spacer()
                Image(systemName: "cross.case.fill")
                    .font(.title3)
                    .foregroundStyle(Color(hex: "#27855B")!)
            }

            Divider()

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                summaryBox("最新体重", dogWeights.last.map { ChineseFormat.weight($0.kg) } ?? "未记录")
                summaryBox("14 天便便", "\(recentPoops.count) 次")
                summaryBox("偏软 / 稀便（≥5 分）", "\(softOrLiquidPoops.count) 次", highlight: !softOrLiquidPoops.isEmpty)
                summaryBox("14 天遛狗", "\(recentWalks.count) 次")
            }

            // 便便记录明细（最新 10 条 + 全部偏软/稀便异常记录）
            VStack(alignment: .leading, spacing: 6) {
                Text("近期便便记录（1–7 性状标准，含全部 ≥5 分异常）")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                if displayed.isEmpty {
                    Text("近 14 天暂无便便记录。")
                        .font(.caption)
                        .foregroundStyle(.gray)
                } else {
                    ForEach(displayed) { ev in
                        HStack {
                            Text(ChineseFormat.dateTime(ev.timestamp))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.black)
                            Spacer()
                            if let score = ev.stoolScore, let info = StoolScoreInfo.info(for: score) {
                                Text(info.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(score >= 5 ? .orange : Color(hex: "#27855B")!)
                            } else {
                                Text("未评分").font(.caption).foregroundStyle(.gray)
                            }
                        }
                        if let note = ev.note, !note.isEmpty {
                            Text("备注：\(note)")
                                .font(.caption2)
                                .foregroundStyle(.gray)
                        }
                    }
                    if omittedCount > 0 {
                        Text("另有 \(omittedCount) 条更早正常便便记录未展开。")
                            .font(.caption2)
                            .foregroundStyle(.gray)
                            .padding(.top, 2)
                    }
                }
            }

            // 体重走势图与历史明细
            if !dogWeights.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("体重走势与记录（最新 6 条）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)

                    if dogWeights.count >= 2 {
                        Chart(dogWeights.suffix(12)) { entry in
                            LineMark(
                                x: .value("日期", entry.date),
                                y: .value("体重", entry.kg)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(Color(hex: "#27855B")!)
                            PointMark(
                                x: .value("日期", entry.date),
                                y: .value("体重", entry.kg)
                            )
                            .foregroundStyle(Color(hex: "#27855B")!)
                        }
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                                AxisValueLabel {
                                    if let d = value.as(Date.self) {
                                        Text(ChineseFormat.shortMonthDay(d))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.gray)
                                    }
                                }
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let kg = value.as(Double.self) {
                                        Text(String(format: "%.1f", kg))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.gray)
                                    }
                                }
                            }
                        }
                        .frame(height: 92)
                    }

                    ForEach(dogWeights.reversed().prefix(6)) { w in
                        HStack {
                            Text(ChineseFormat.fullDate(w.date))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.black)
                            if let note = w.note, !note.isEmpty {
                                Text(note).font(.caption2).foregroundStyle(.gray)
                            }
                            Spacer()
                            Text(ChineseFormat.weight(w.kg))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.black)
                        }
                    }
                }
            }

            Divider()
            Text("说明：本摘要由主人使用「带狗去」本地记录生成，仅供参考沟通，不构成医疗诊断。14 天内另记录尿尿 \(recentPees.count) 次。")
                .font(.caption2)
                .foregroundStyle(.gray)
        }
        .padding(18)
    }

    private func summaryBox(_ title: String, _ value: String, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.gray)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(highlight ? .orange : .black)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.96), in: RoundedRectangle(cornerRadius: 8))
    }

    @MainActor
    private func renderImage() {
        let renderer = ImageRenderer(
            content: reportSheetView
                .frame(width: 390)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .environment(\.locale, ChineseFormat.locale)
        )
        renderer.scale = 3.0
        renderedImage = renderer.uiImage
    }
}
