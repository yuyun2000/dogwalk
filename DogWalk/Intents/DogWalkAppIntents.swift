import AppIntents
import DogWalkCore
import Foundation
import SwiftData

// MARK: - AppEntity（向快捷指令、Siri、Apple Intelligence 暴露「狗狗」实体）

struct DogAppEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "狗狗"
    static let defaultQuery = DogAppEntityQuery()

    let id: UUID
    let name: String
    let breed: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: breed.isEmpty ? nil : "\(breed)"
        )
    }
}

struct DogAppEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [DogAppEntity] {
        let all = try await suggestedEntities()
        return all.filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [DogAppEntity] {
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        return dogs.map { DogAppEntity(id: $0.id, name: $0.name, breed: $0.breed) }
    }

    @MainActor
    func defaultResult() async -> DogAppEntity? {
        try? await suggestedEntities().first
    }
}

// MARK: - 1. 一键开始遛狗（支持操作按钮 / 快捷指令 / Siri / NFC 贴纸）

struct StartDogWalkIntent: AppIntent {
    static let title: LocalizedStringResource = "开始遛狗"
    static let description = IntentDescription("立即打开「带狗去」并开始记录本次遛狗轨迹与时长，支持绑定操作按钮或 NFC 贴纸。")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)
        WalkSessionManager.shared.attach(modelContext: context)

        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first

        let guide = target.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }
        WalkSessionManager.shared.startPhoneWalk(
            dogIDs: target.map { [$0.id] } ?? [],
            dogName: target?.name ?? "狗狗",
            puppyCapMinutes: guide?.singleWalkCapMinutes,
            presentSheet: true
        )
        guard WalkSessionManager.shared.isRecording else {
            return .result(dialog: "没能开始记录，请打开带狗去查看提示。")
        }
        let label = WalkSessionManager.shared.activeDogName
        return .result(dialog: "已开始带 \(label) 遛狗，正在记录轨迹。")
    }
}

// MARK: - 2. 一键结束遛狗（返回摘要文本，方便串联其他快捷指令）

struct EndDogWalkIntent: AppIntent {
    static let title: LocalizedStringResource = "结束遛狗"
    static let description = IntentDescription("结束当前正在进行的遛狗记录，并返回本次时长与距离摘要。")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard WalkSessionManager.shared.isRecording else {
            return .result(value: "当前没有进行中的遛狗。", dialog: "当前没有进行中的遛狗。")
        }
        let wasWatch = WalkSessionManager.shared.activeSource == .watch
        let saved = await WalkSessionManager.shared.finishWalk()
        let summary: String
        if let saved {
            summary = "已结束遛狗：时长 \(ChineseFormat.duration(TimeInterval(saved.activeSeconds)))，距离 \(ChineseFormat.distance(saved.distanceMeters))。"
        } else if wasWatch {
            summary = "已请求结束，请在 Apple Watch 确认是否保存成功。"
        } else {
            summary = "未能保存，请打开带狗去重试。"
        }
        return .result(value: summary, dialog: "\(summary)")
    }
}

// MARK: - 3. 一键记尿尿（遛狗中自动挂到轨迹，平时在家/阳台直接独立记录）

struct LogPeeIntent: AppIntent {
    static let title: LocalizedStringResource = "记一次尿尿"
    static let description = IntentDescription("快速记录狗狗尿尿；遛狗中自动打点在轨迹上，平时在家也会独立记入当天记录。")

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @Parameter(title: "备注")
    var note: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first

        guard WalkSessionManager.shared.logQuickEvent(type: .pee, dogID: dog?.id ?? (WalkSessionManager.shared.isRecording ? nil : target?.id), note: note) != nil else {
            return .result(dialog: "未能保存，请打开带狗去查看提示。")
        }
        if WalkSessionManager.shared.isRecording && WalkSessionManager.shared.activeSource == .watch {
            return .result(dialog: "已发给手表，请在手表上确认。")
        }
        let name = WalkSessionManager.shared.isRecording ? WalkSessionManager.shared.activeDogName : (target?.name ?? "我的狗狗")
        return .result(dialog: "已为 \(name) 记录一次尿尿。")
    }
}

// MARK: - 4. 一键记便便（可选 1-7 便便评分）

struct LogPoopIntent: AppIntent {
    static let title: LocalizedStringResource = "记一次便便"
    static let description = IntentDescription("快速记录狗狗便便及可选的 1–7 性状评分，支持遛狗中或在家独立记录。")

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @Parameter(title: "便便评分（1-7，2-3为理想）", inclusiveRange: (1, 7))
    var stoolScore: Int?

    @Parameter(title: "备注")
    var note: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first

        let safeScore = stoolScore.flatMap { (1...7).contains($0) ? $0 : nil }
        guard WalkSessionManager.shared.logQuickEvent(type: .poop, stoolScore: safeScore, dogID: dog?.id ?? (WalkSessionManager.shared.isRecording ? nil : target?.id), note: note) != nil else {
            return .result(dialog: "未能保存，请打开带狗去查看提示。")
        }
        if WalkSessionManager.shared.isRecording && WalkSessionManager.shared.activeSource == .watch {
            return .result(dialog: "已发给手表，请在手表上确认。")
        }
        let name = WalkSessionManager.shared.isRecording ? WalkSessionManager.shared.activeDogName : (target?.name ?? "我的狗狗")
        let scoreDesc = safeScore.map { "（性状 \($0) 分）" } ?? ""
        return .result(dialog: "已为 \(name) 记录一次便便\(scoreDesc)。")
    }
}

// MARK: - 5. 记体重

struct LogWeightIntent: AppIntent {
    static let title: LocalizedStringResource = "记录狗狗体重"
    static let description = IntentDescription("记录一次狗狗体重（公斤）。")

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @Parameter(title: "体重（公斤）", inclusiveRange: (0.1, 150.0))
    var kg: Double

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard kg.isFinite, kg > 0, kg <= 150 else {
            return .result(dialog: "体重数值需在 0.1 至 150 公斤之间。")
        }
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        guard let target else {
            return .result(dialog: "请先在带狗去里添加一只狗狗。")
        }
        context.insert(WeightEntryEntity(dogID: target.id, date: .now, kg: kg))
        PersistenceHelper.save(context)
        WalkSessionManager.shared.afterDataChanged(context: context)
        return .result(dialog: "已记录 \(target.name) 体重 \(ChineseFormat.weight(kg))。")
    }
}

// MARK: - 6. 只读查询意图（服务快捷指令自动化 & Siri & Agent L1）

struct GetTodayWalkSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "查看今日遛狗摘要"
    static let description = IntentDescription("返回今天的遛狗次数、累计时长、距离与最近便便时间。")

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let context = DogWalkModelContainer.shared.mainContext
        DogWalkModelContainer.seedInitialDataIfNeeded(context: context)

        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        let targetID = target?.id
        let guide = target.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }

        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        let allWalks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
        let allLocalHealthWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>())) ?? []
        let walks = allWalks.filter { w in
            w.startDate >= startOfDay && DogRecordScope(targetID).includes(walkDogIDs: w.dogIDs)
        }
        let localWalks = allLocalHealthWalks.filter { w in
            w.startDate >= startOfDay && DogRecordScope(targetID).includes(walkDogIDs: w.dogIDs)
        }
        let events = (try? context.fetch(FetchDescriptor<WalkEventEntity>())) ?? []
        let lastPoop = events
            .filter { $0.type == .poop && DogRecordScope(targetID).includes(eventDogID: $0.dogID) }
            .max(by: { $0.timestamp < $1.timestamp })?.timestamp

        let totalSec = walks.reduce(0) { $0 + $1.activeSeconds } + localWalks.reduce(0) { $0 + $1.activeSeconds }
        let totalDist = walks.reduce(0.0) { $0 + $1.distanceMeters } + localWalks.reduce(0.0) { $0 + $1.distanceMeters }
        let totalCount = walks.count + localWalks.count
        let name = target?.name ?? "狗狗"
        let goalText = guide.map { "今日建议约 \($0.dailyGoalMinutes) 分钟" } ?? ""
        let poopText = lastPoop.map { "上次便便在 \(ChineseFormat.elapsedSince($0))" } ?? "暂无便便记录"

        let summary = "今天带 \(name) 遛了 \(totalCount) 次，共 \(ChineseFormat.duration(TimeInterval(totalSec)))（\(ChineseFormat.distance(totalDist))）。\(goalText)；\(poopText)。"
        return .result(value: summary, dialog: "\(summary)")
    }
}

struct GetLastPoopIntent: AppIntent {
    static let title: LocalizedStringResource = "查询上次便便时间"
    static let description = IntentDescription("查询狗狗最近一次便便距离现在多久以及性状评分。")

    @Parameter(title: "狗狗")
    var dog: DogAppEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let context = DogWalkModelContainer.shared.mainContext
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let target = dogs.first { $0.id == dog?.id } ?? dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        let targetID = target?.id
        let events = (try? context.fetch(FetchDescriptor<WalkEventEntity>())) ?? []
        guard let last = events
            .filter({ $0.type == .poop && DogRecordScope(targetID).includes(eventDogID: $0.dogID) })
            .max(by: { $0.timestamp < $1.timestamp }) else {
            return .result(value: "暂无便便记录。", dialog: "目前还没有便便记录。")
        }
        let elapsed = ChineseFormat.elapsedSince(last.timestamp)
        let scoreText = last.stoolScore.flatMap { StoolScoreInfo.info(for: $0)?.label }.map { "，\($0)" } ?? ""
        let msg = "\(target?.name ?? "狗狗")上次便便在 \(ChineseFormat.dateTime(last.timestamp))（\(elapsed)）\(scoreText)。"
        return .result(value: msg, dialog: "\(msg)")
    }
}

// MARK: - 预置 Siri & 快捷指令中文短语

struct DogWalkShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDogWalkIntent(),
            phrases: [
                "用\(.applicationName)开始遛狗",
                "在\(.applicationName)里开始遛狗",
                "\(.applicationName)出门遛狗"
            ],
            shortTitle: "开始遛狗",
            systemImageName: "figure.walk"
        )
        AppShortcut(
            intent: LogPeeIntent(),
            phrases: [
                "用\(.applicationName)记一次尿尿",
                "\(.applicationName)记录尿尿"
            ],
            shortTitle: "记尿尿",
            systemImageName: "drop.fill"
        )
        AppShortcut(
            intent: LogPoopIntent(),
            phrases: [
                "用\(.applicationName)记一次便便",
                "\(.applicationName)记录便便"
            ],
            shortTitle: "记便便",
            systemImageName: "leaf.fill"
        )
        AppShortcut(
            intent: GetTodayWalkSummaryIntent(),
            phrases: [
                "用\(.applicationName)查今天遛了多久",
                "\(.applicationName)今日遛狗摘要"
            ],
            shortTitle: "今日遛狗摘要",
            systemImageName: "pawprint.fill"
        )
    }
}
