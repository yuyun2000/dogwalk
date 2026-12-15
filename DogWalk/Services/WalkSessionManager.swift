import ActivityKit
import CoreLocation
import DogWalkCore
import Foundation
import HealthKit
import MapKit
import Observation
import OSLog
import SwiftData
import UIKit
import WatchConnectivity
import WidgetKit

private struct PhoneActiveCheckpoint: Codable, Sendable {
    let walkID: UUID
    let startDate: Date
    let dogIDs: [UUID]
    let dogName: String
    let puppyCapMinutes: Int?
    let accumulatedActiveSeconds: TimeInterval
    let distanceMeters: Double
    let points: [RoutePoint]
    let events: [WalkEventDTO]
    var savedAt: Date?
    var finishRequested: Bool?
    var note: String?
}

@MainActor
@Observable
final class WalkSessionManager: NSObject {
    static let shared = WalkSessionManager()

    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "WalkSession")

    // 当前活动状态（手机独立模式 或 手表实时镜像）
    var isRecording = false
    var isPaused = false
    var activeWalkID: UUID?
    var activeStartDate: Date?
    var activeElapsedSeconds: Int = 0
    var activeDistanceMeters: Double = 0
    var activeSource: WalkSource = .phone
    var activeDogIDs: [UUID] = []
    var activeDogName: String = "狗狗"
    var activePuppyCapMinutes: Int?
    var activePoints: [RoutePoint] = []
    var activeEvents: [WalkEventDTO] = []
    var activeAverageHeartRate: Double?
    var hasTriggeredPuppyCapAlert = false
    var autoEndSuggestion: AutoEndDetectionReason?
    var shouldPresentActiveWalk = false
    var pendingRecoveredWalkCount = 0
    private var hasPromptedAutoEnd = false

    // 手表连接状态
    var isWatchPaired = false
    var isWatchAppInstalled = false
    var isWatchReachable = false
    var lastWatchSyncMessage: String?

    // 定位授权状态
    var locationAuthStatus: CLAuthorizationStatus = .notDetermined
    var latestLocation: CLLocation?
    var lastLocationErrorDate: Date?
    private(set) var undoableEventID: UUID?
    var statusBanner: String? {
        didSet { undoableEventID = nil }
    }
    var recordingNotice: String?
    var canSendWatchCommand: Bool {
        mirroredWorkoutSession != nil || (WCSession.isSupported() && WCSession.default.isReachable)
    }
    private var confirmedWatchID: UUID?
    private var lastClosedWatchID: UUID?
    private var lastSentCommandTime: TimeInterval = 0

    private let locationManager = CLLocationManager()
    private var timerTask: Task<Void, Never>?
    private var accumulatedActiveSeconds: TimeInterval = 0
    private var segmentResumeDate: Date?
    private var pauseStartDate: Date?
    private var pauseIntervals: [DateInterval] = []
    private var lastAutoEndCheckDate: Date?
    private var lastCheckpointDate: Date?
    private var lastLiveActivityUpdateDate: Date?
    private var lastLiveActivityDistance: Double = 0

    private var modelContext: ModelContext?
    private var hasActivatedInfrastructure = false
    private var currentActivity: Activity<DogWalkActivityAttributes>?
    private var mirroredWorkoutSession: HKWorkoutSession?
    private var pendingHomeCompletion: (@MainActor (GeoCoordinate?, String) -> Void)?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 4
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
        locationAuthStatus = locationManager.authorizationStatus
    }

    /// 幂等挂载主容器与跨端基础设施（防止 Intent 重复激活或用临时容器覆盖主 Context）。
    func attach(modelContext: ModelContext) {
        if self.modelContext == nil {
            self.modelContext = modelContext
        }
        guard !hasActivatedInfrastructure else { return }
        hasActivatedInfrastructure = true

        ReminderService.shared.configureForegroundPresentation()
        activateWatchConnectivity()
        registerDarwinCommandObserver()
        HealthKitManager.shared.registerWorkoutMirroringHandler { [weak self] session in
            Task { @MainActor in
                self?.handleMirroredWorkoutSession(session)
            }
        }
        Task {
            await cleanupOrphanLiveActivitiesIfIdle()
        }
        recoverPhoneCheckpointIfNeeded()
        retryFailedWatchPackagesIfNeeded()
        processPendingWidgetCommands()
        refreshWidgetSnapshot()
    }

    func requestLocationPermission() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            locationManager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    /// 轻量单次定位：供足迹地图与选点页快速定位到用户附近，避免地图默认缩放到全国视图。
    func requestCurrentLocationOnce() {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            if let cached = locationManager.location,
               cached.horizontalAccuracy >= 0,
               abs(cached.timestamp.timeIntervalSinceNow) <= 120 {
                latestLocation = cached
            } else if !isRecording || activeSource == .watch || isPaused {
                locationManager.requestLocation()
            }
        }
    }

    /// 供「地图选点设为家」实时反查可读地址标签。
    func reverseGeocodeLabel(for coordinate: GeoCoordinate) async -> String {
        let (place, city) = await reverseGeocode(coordinate: coordinate)
        let label = [city, place].compactMap { $0 }.joined(separator: " · ")
        return label.isEmpty ? "已选位置" : label
    }

    /// 捕获当前坐标用于设置“家”的位置（真正异步等待单次定位回调，不再立即报错）。
    func requestSingleLocationForHome(completion: @escaping @MainActor (GeoCoordinate?, String) -> Void) {
        let status = locationManager.authorizationStatus
        if status == .denied || status == .restricted {
            completion(nil, "定位权限已关闭，请前往系统「设置 → 带狗去 → 位置」开启后重试。")
            return
        }
        if let loc = latestLocation ?? locationManager.location,
           loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 100,
           abs(loc.timestamp.timeIntervalSinceNow) <= 300 {
            let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            Task {
                let (place, city) = await reverseGeocode(coordinate: coord)
                let label = [city, place].compactMap { $0 }.joined(separator: " · ")
                completion(coord, label.isEmpty ? "当前位置" : label)
            }
            return
        }

        pendingHomeCompletion = completion
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else {
            locationManager.requestLocation()
        }
    }

    // MARK: - 启动 / 暂停 / 结束遛狗（手机独立模式 & Watch 镜像控制）

    // A first walk (including a shortcut) should have a stable owner even without a profile form.
    func firstDog(name: String) -> DogEntity? {
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        guard let dogs = try? context.fetch(FetchDescriptor<DogEntity>()) else { return nil }
        if let existing = dogs.first(where: { $0.id == AppSettingsStore.shared.selectedDogID }) ?? dogs.first {
            return existing
        }
        let dog = DogEntity(name: QuickStartProfile.name(name), energyLevel: .medium)
        context.insert(dog)
        guard PersistenceHelper.save(context) else {
            context.delete(dog)
            return nil
        }
        AppSettingsStore.shared.selectedDogID = dog.id
        syncDogsCatalogToWatch()
        return dog
    }

    func startPhoneWalk(dogIDs: [UUID], dogName: String, puppyCapMinutes: Int?, presentSheet: Bool = false, firstDogName: String = "") {
        guard !isRecording else {
            if presentSheet { shouldPresentActiveWalk = true }
            return
        }

        // Do not overwrite an interrupted walk if the previous recovery could not save it.
        if FileManager.default.fileExists(atPath: checkpointURL.path) {
            recoverPhoneCheckpointIfNeeded()
            guard !FileManager.default.fileExists(atPath: checkpointURL.path) else {
                statusBanner = "上次散步尚未保存，请检查存储空间后重试。"
                return
            }
        }
        let owner = dogIDs.isEmpty ? firstDog(name: firstDogName) : nil
        guard !dogIDs.isEmpty || owner != nil else {
            statusBanner = "暂时无法保存狗狗档案，请稍后重试。"
            return
        }
        recordingNotice = nil
        if locationManager.authorizationStatus == .notDetermined { requestLocationPermission() }
        enablePhoneLocationUpdatesIfAuthorized()

        let now = Date()
        let walkID = UUID()
        isRecording = true
        isPaused = false
        activeWalkID = walkID
        activeStartDate = now
        activeElapsedSeconds = 0
        activeDistanceMeters = 0
        activeSource = .phone
        activeDogIDs = owner.map { [$0.id] } ?? dogIDs
        activeDogName = owner?.name ?? dogName
        activePuppyCapMinutes = puppyCapMinutes
        activePoints = []
        activeEvents = []
        activeAverageHeartRate = nil
        hasTriggeredPuppyCapAlert = false
        hasPromptedAutoEnd = false
        autoEndSuggestion = nil
        accumulatedActiveSeconds = 0
        segmentResumeDate = now
        pauseStartDate = nil
        pauseIntervals = []
        lastAutoEndCheckDate = now
        lastLiveActivityUpdateDate = now
        lastLiveActivityDistance = 0
        statusBanner = nil

        // 仅在缓存定位足够新鲜（<=15s）时作为首点，防止陈旧缓存坐标导致轨迹错位或跳变
        if let initial = locationManager.location,
           initial.horizontalAccuracy >= 0, initial.horizontalAccuracy <= 65,
           abs(initial.timestamp.timeIntervalSinceNow) <= 15 {
            appendLocation(initial, startDate: now)
        }

        startTickTimer()
        startLiveActivity()
        saveCheckpoint()
        refreshWidgetSnapshot()
        if presentSheet {
            shouldPresentActiveWalk = true
        }
        haptic(.medium)
    }

    private func enablePhoneLocationUpdatesIfAuthorized() {
        let status = locationManager.authorizationStatus
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
            locationManager.startUpdatingLocation()
        }
    }

    func togglePause() {
        guard isRecording else { return }
        if activeSource == .watch {
            let stamp = max(Date.now.timeIntervalSince1970, lastSentCommandTime + 0.001)
            lastSentCommandTime = stamp
            sendCommandToWatch(MirrorWalkLivePayload(
                kind: .phoneCommand, walkID: confirmedWatchID, command: .togglePause,
                pauseRequested: !isPaused, commandTime: stamp
            ))
            recordingNotice = "等待手表确认，未响应时请在手表操作。"
            return
        }

        let now = Date()
        if isPaused {
            if let pauseStart = pauseStartDate {
                pauseIntervals.append(DateInterval(start: pauseStart, end: now))
            }
            pauseStartDate = nil
            isPaused = false
            recordingNotice = nil
            segmentResumeDate = now
            if activeSource == .phone {
                enablePhoneLocationUpdatesIfAuthorized()
            }
        } else {
            if let resume = segmentResumeDate {
                accumulatedActiveSeconds += now.timeIntervalSince(resume)
            }
            segmentResumeDate = nil
            pauseStartDate = now
            isPaused = true
            if activeSource == .phone {
                locationManager.stopUpdatingLocation()
            }
        }
        saveCheckpoint()
        updateLiveActivity(force: true)
        haptic(.light)
    }

    @discardableResult
    func finishWalk(note: String? = nil) async -> WalkEntity? {
        guard isRecording, let walkID = activeWalkID, let startDate = activeStartDate else { return nil }

        // 关键数据权威原则：Watch 联动模式下权威数据（双频 GPS、心率、全量事件）在手表端；
        // iPhone 端仅下发结束指令并等待手表 transferFile 回传，绝不本地插入空轨迹占位记录导致去重丢弃真实轨迹！
        if activeSource == .watch {
            sendCommandToWatch(MirrorWalkLivePayload(
                kind: .phoneCommand, walkID: confirmedWatchID, command: .endWalk, finishNote: note
            ))
            recordingNotice = "正在请求手表结束。若未响应，请在手表上保存。"
            return nil
        }

        timerTask?.cancel()
        timerTask = nil
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false

        let endDate = Date()
        if !isPaused, let resume = segmentResumeDate {
            accumulatedActiveSeconds += endDate.timeIntervalSince(resume)
        } else if isPaused, let pauseStart = pauseStartDate {
            pauseIntervals.append(DateInterval(start: pauseStart, end: endDate))
        }
        let finalSeconds = max(1, Int(accumulatedActiveSeconds.rounded()))
        let thinnedPoints = GeoMath.thin(points: activePoints)
        // Recomputing from the flattened points would count motion during pauses.
        let finalDistance = activeDistanceMeters
        let eventsSnapshot = activeEvents
        let dogsSnapshot = activeDogIDs
        let hrSnapshot = activeAverageHeartRate
        let pausesSnapshot = pauseIntervals

        // Freeze the clock and keep a retryable draft until the store accepts the walk.
        segmentResumeDate = nil
        isPaused = true
        pauseStartDate = endDate
        activeElapsedSeconds = finalSeconds
        saveCheckpoint(finishRequested: true, note: note)
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        let defaultWalker = fetchDefaultWalker(context: context)
        let entity = WalkEntity(
            id: walkID,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: finalSeconds,
            distanceMeters: finalDistance,
            averageHeartRate: nil,
            source: .phone,
            walkerID: defaultWalker?.id,
            walkerName: defaultWalker?.name ?? "我",
            hkWorkoutID: nil,
            dogIDs: dogsSnapshot,
            placeName: nil,
            cityName: nil,
            note: note,
            points: thinnedPoints,
            updatedAt: .now
        )
        guard storeWalk(entity, events: eventsSnapshot, localHeartRate: hrSnapshot, in: context) != nil else {
            recordingNotice = "保存失败，已暂停。请检查剩余空间，再点「结束保存」。"
            statusBanner = recordingNotice
            startTickTimer()
            updateLiveActivity(force: true)
            return nil
        }
        clearCheckpoint()
        resetActiveState()
        statusBanner = "已保存这次散步 · " + ChineseFormat.duration(TimeInterval(finalSeconds))
        afterDataChanged(context: context)
        haptic(.success)
        await endLiveActivity()

        // 异步补全逆地理地名与 Apple 健康写入并回填（重新在主上下文按 walkID 查询，避免覆盖用户已编辑或已删除记录）
        let firstCoord = thinnedPoints.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        let writeMode = AppSettingsStore.shared.hkWriteMode
        let container = context.container
        Task { [weak self] in
            guard let self else { return }
            if let firstCoord {
                let (placeName, cityName) = await self.reverseGeocode(coordinate: firstCoord)
                if placeName != nil || cityName != nil {
                    let bgContext = ModelContext(container)
                    bgContext.autosaveEnabled = false
                    if let walks = try? bgContext.fetch(FetchDescriptor<WalkEntity>()),
                       let latest = walks.first(where: { $0.id == walkID }),
                       latest.placeName == nil {
                        latest.placeName = placeName
                        latest.cityName = latest.cityName ?? cityName
                        latest.updatedAt = .now
                        if PersistenceHelper.save(bgContext) {
                            self.afterDataChanged(context: context)
                        }
                    }
                }
            }
            if writeMode != .localOnly {
                if let hkID = await HealthKitManager.shared.saveWalkToHealthKit(
                    walkID: walkID,
                    dogIDs: dogsSnapshot,
                    startDate: startDate,
                    endDate: endDate,
                    distanceMeters: finalDistance,
                    points: thinnedPoints,
                    pauseIntervals: pausesSnapshot,
                    writeMode: writeMode
                ) {
                    // Apple 健康训练 UUID 仅写入本机专属健康存储区，不写入 CloudKit 同步记录。
                    let linkContext = ModelContext(container)
                    linkContext.autosaveEnabled = false
                    LocalHealthBoundary.upsertLink(walkID: walkID, hkWorkoutID: hkID, in: linkContext)
                    PersistenceHelper.save(linkContext)
                }
            }
        }

        return entity
    }

    /// 手表失联/没电时的逃生通道：仅退出手机端镜像与灵动岛，不写入任何占位记录（手表侧记录仍完整保留，恢复连接后可照常传回）。
    func detachWatchMirror() async {
        guard isRecording, activeSource == .watch else { return }
        resetActiveState()
        await endLiveActivity()
        refreshWidgetSnapshot()
        statusBanner = "已退出手机同步显示；手表若仍在记录，回到连接范围后会自动回传。"
    }

    /// Isolate failed inserts from the UI context so a retry cannot save two copies.
    private func storeWalk(
        _ entity: WalkEntity,
        events eventsSnapshot: [WalkEventDTO],
        localHeartRate: Double? = nil,
        localHKWorkoutID: UUID? = nil,
        in parent: ModelContext
    ) -> ModelContext? {
        let context = ModelContext(parent.container)
        context.autosaveEnabled = false
        let walkID = entity.id
        let dogsSnapshot = entity.dogIDs
        entity.averageHeartRate = nil
        entity.hkWorkoutID = nil
        context.insert(entity)
        LocalHealthBoundary.upsertLink(
            walkID: walkID,
            hkWorkoutID: localHKWorkoutID,
            averageHeartRate: localHeartRate,
            in: context
        )

        for ev in eventsSnapshot {
            let evEntity = WalkEventEntity(
                id: ev.id,
                walkID: walkID,
                type: ev.type,
                timestamp: ev.timestamp,
                latitude: ev.latitude,
                longitude: ev.longitude,
                stoolScore: ev.stoolScore,
                dogID: ev.dogID ?? dogsSnapshot.first,
                socialItemID: ev.socialItemID,
                reaction: ev.reaction,
                note: ev.note
            )
            context.insert(evEntity)
            if ev.type == .social, let itemID = ev.socialItemID, let dogID = ev.dogID ?? dogsSnapshot.first {
                context.insert(SocialExposureEntity(
                    id: ev.id,
                    dogID: dogID,
                    itemID: itemID,
                    date: ev.timestamp,
                    reaction: ev.reaction ?? .pending,
                    walkID: walkID,
                    note: ev.note
                ))
            }
        }

        guard PersistenceHelper.save(context) else { return nil }
        return context
    }

    func discardActiveWalk() async {
        if activeSource == .watch {
            sendCommandToWatch(MirrorWalkLivePayload(kind: .phoneCommand, walkID: confirmedWatchID, command: .discardWalk))
            recordingNotice = "等待手表确认放弃。若未响应，请在手表操作。"
            return
        }
        timerTask?.cancel()
        timerTask = nil
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        clearCheckpoint()
        resetActiveState()
        await endLiveActivity()
        refreshWidgetSnapshot()
    }

    // MARK: - 打点（支持遛狗中打点 + 在家/阳台独立随手记）

    @discardableResult
    func logQuickEvent(
        type: WalkEventType,
        stoolScore: Int? = nil,
        dogID: UUID? = nil,
        socialItemID: UUID? = nil,
        reaction: SocialReaction? = nil,
        note: String? = nil,
        firstDogName: String = ""
    ) -> WalkEventDTO? {
        if isRecording, activeSource == .watch, !canSendWatchCommand {
            recordingNotice = "手表暂时无法连接，这次没记上。请在手表上记录。"
            statusBanner = recordingNotice
            return nil
        }
        let loc = isRecording ? (latestLocation ?? locationManager.location) : nil
        let resolvedDogID = isRecording ? (dogID ?? activeDogIDs.first) : (dogID ?? firstDog(name: firstDogName)?.id)
        guard isRecording || resolvedDogID != nil else {
            statusBanner = "暂时无法保存狗狗档案，请稍后重试。"
            return nil
        }

        let event = WalkEventDTO(
            walkID: isRecording ? activeWalkID : nil,
            type: type,
            timestamp: .now,
            latitude: loc?.coordinate.latitude,
            longitude: loc?.coordinate.longitude,
            stoolScore: stoolScore,
            dogID: resolvedDogID,
            socialItemID: socialItemID,
            reaction: SocialReaction.recorded(for: type, choice: reaction),
            note: note
        )

        if isRecording {
            activeEvents.append(event)
            saveCheckpoint()
            updateLiveActivity(force: true)
            if activeSource == .watch {
                sendCommandToWatch(MirrorWalkLivePayload(kind: .phoneCommand, walkID: confirmedWatchID, command: .logEvent, singleEvent: event.forCompanion))
                recordingNotice = "已请求手表记录，等待确认。"
            }
        } else {
            let parent = modelContext ?? DogWalkModelContainer.shared.mainContext
            let context = ModelContext(parent.container)
            context.autosaveEnabled = false
            context.insert(WalkEventEntity(
                id: event.id,
                walkID: nil,
                type: event.type,
                timestamp: event.timestamp,
                latitude: event.latitude,
                longitude: event.longitude,
                stoolScore: event.stoolScore,
                dogID: resolvedDogID,
                socialItemID: socialItemID,
                reaction: event.reaction,
                note: note
            ))
            if type == .social, let socialItemID, let resolvedDogID {
                context.insert(SocialExposureEntity(
                    id: event.id,
                    dogID: resolvedDogID,
                    itemID: socialItemID,
                    date: event.timestamp,
                    reaction: event.reaction ?? .pending,
                    walkID: nil,
                    note: note
                ))
            }
            guard PersistenceHelper.save(context) else {
                statusBanner = "这次没有记上，请检查储存空间后重试。"
                return nil
            }
            afterDataChanged(context: parent)
        }

        if isRecording && activeSource == .watch {
            statusBanner = recordingNotice
            return event
        }
        haptic(.success)
        statusBanner = "已记录：\(note ?? type.displayName)\(stoolScore.map { "（\($0)分）" } ?? "")"
        if !isRecording, type == .pee || type == .poop || type == .note {
            undoableEventID = event.id
        }
        return event
    }

    func undoLastStandaloneEvent() {
        guard let id = undoableEventID else { return }
        let parent = modelContext ?? DogWalkModelContainer.shared.mainContext
        let context = ModelContext(parent.container)
        context.autosaveEnabled = false
        guard let events = try? context.fetch(FetchDescriptor<WalkEventEntity>()),
              let event = events.first(where: { $0.id == id }),
              event.walkID == nil, event.type != .social else {
            statusBanner = "找不到这条记录，请查看时间线。"
            return
        }
        context.delete(event)
        guard PersistenceHelper.save(context) else {
            statusBanner = "未能撤销，请在记录列表中重试。"
            return
        }
        afterDataChanged(context: parent)
        statusBanner = "已撤销这条随手记"
    }

    // MARK: - 控制中心 / 锁屏小组件投递的待执行命令

    func processPendingWidgetCommands() {
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        let commands = PendingWalkCommand.dequeueAll()
        guard !commands.isEmpty else { return }

        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let targetDog = dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first

        for cmd in commands {
            switch cmd.action {
            case .startWalk:
                if !isRecording {
                    let guide = targetDog.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }
                    startPhoneWalk(
                        dogIDs: targetDog.map { [$0.id] } ?? [],
                        dogName: targetDog?.name ?? "狗狗",
                        puppyCapMinutes: guide?.singleWalkCapMinutes,
                        presentSheet: true
                    )
                } else {
                    shouldPresentActiveWalk = true
                }
            case .logPee:
                logQuickEvent(type: .pee, dogID: cmd.dogID ?? targetDog?.id, note: cmd.note)
            case .logPoop:
                logQuickEvent(type: .poop, stoolScore: cmd.stoolScore, dogID: cmd.dogID ?? targetDog?.id, note: cmd.note)
            }
        }
    }

    // MARK: - 同步快照给小组件 + 重新安排本地提醒 + Agent 后台同步 + 推送手表摘要

    func afterDataChanged(context: ModelContext, triggerAgentSync: Bool = true) {
        refreshWidgetSnapshot(context: context)
        syncDogsCatalogToWatch()
        if triggerAgentSync {
            AgentExportService.shared.scheduleSync(context: context, settings: AppSettingsStore.shared)
        }
        rescheduleReminders(context: context)
    }

    func rescheduleReminders(context: ModelContext) {
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let activeDog = dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        let activeDogID = activeDog?.id
        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        let walks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
        let localHealthWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>())) ?? []
        let walkedToday = walks.contains { w in
            w.startDate >= startOfDay && DogRecordScope(activeDogID).includes(walkDogIDs: w.dogIDs)
        } || localHealthWalks.contains { w in
            w.startDate >= startOfDay && DogRecordScope(activeDogID).includes(walkDogIDs: w.dogIDs)
        }
        let events = (try? context.fetch(FetchDescriptor<WalkEventEntity>())) ?? []
        let lastPoop = events
            .filter { $0.type == .poop && DogRecordScope(activeDogID).includes(eventDogID: $0.dogID) }
            .max(by: { $0.timestamp < $1.timestamp })?.timestamp
        let dogName = activeDog?.name ?? "狗狗"
        Task {
            await ReminderService.shared.rescheduleAll(
                settings: AppSettingsStore.shared,
                dogName: dogName,
                walkedToday: walkedToday,
                lastPoopDate: lastPoop
            )
        }
    }

    @discardableResult
    func refreshWidgetSnapshot(context overrideContext: ModelContext? = nil) -> WidgetWalkSnapshot {
        let context = overrideContext ?? modelContext ?? DogWalkModelContainer.shared.mainContext
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let activeDog = dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        let activeDogID = activeDog?.id
        let guide = activeDog.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }

        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        let walks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
        let localHealthWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>())) ?? []
        let todayWalks = walks.filter { w in
            w.startDate >= startOfDay && DogRecordScope(activeDogID).includes(walkDogIDs: w.dogIDs)
        }
        let todayLocalHealthWalks = localHealthWalks.filter { w in
            w.startDate >= startOfDay && DogRecordScope(activeDogID).includes(walkDogIDs: w.dogIDs)
        }
        let events = (try? context.fetch(FetchDescriptor<WalkEventEntity>())) ?? []
        let dogEvents = events.filter { ev in
            DogRecordScope(activeDogID).includes(eventDogID: ev.dogID)
        }
        let lastPoop = dogEvents.filter { $0.type == .poop }.max(by: { $0.timestamp < $1.timestamp })?.timestamp
        let lastPee = dogEvents.filter { $0.type == .pee }.max(by: { $0.timestamp < $1.timestamp })?.timestamp

        let snapshot = WidgetWalkSnapshot(
            dogName: activeDog?.name ?? "狗狗",
            isPuppyMode: guide?.isPuppyProtectionMode ?? false,
            singleWalkCapMinutes: guide?.singleWalkCapMinutes,
            dailyGoalMinutes: guide?.dailyGoalMinutes ?? 60,
            todayWalkCount: todayWalks.count + todayLocalHealthWalks.count,
            todayActiveSeconds: todayWalks.reduce(0) { $0 + $1.activeSeconds } + todayLocalHealthWalks.reduce(0) { $0 + $1.activeSeconds },
            lastPoopDate: lastPoop,
            lastPeeDate: lastPee,
            isWalkingNow: isRecording,
            currentWalkStartDate: activeStartDate,
            currentWalkDistanceMeters: activeDistanceMeters,
            updatedAt: .now
        )
        snapshot.save()
        WidgetCenter.shared.reloadAllTimelines()
        return snapshot
    }

    // MARK: - 崩溃断点与失败回传重试

    private var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("DogWalkRuntime", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var checkpointURL: URL {
        supportDirectory.appendingPathComponent("active_walk_checkpoint.json")
    }

    private var watchRetryDirectory: URL {
        let dir = supportDirectory.appendingPathComponent("WatchRetry", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func saveCheckpoint(finishRequested: Bool = false, note: String? = nil) {
        guard isRecording, activeSource == .phone, let walkID = activeWalkID, let startDate = activeStartDate else { return }
        let acc = isPaused ? accumulatedActiveSeconds : (accumulatedActiveSeconds + (segmentResumeDate.map { Date().timeIntervalSince($0) } ?? 0))
        let cp = PhoneActiveCheckpoint(
            walkID: walkID,
            startDate: startDate,
            dogIDs: activeDogIDs,
            dogName: activeDogName,
            puppyCapMinutes: activePuppyCapMinutes,
            accumulatedActiveSeconds: acc,
            distanceMeters: activeDistanceMeters,
            points: activePoints,
            events: activeEvents,
            savedAt: .now,
            finishRequested: finishRequested,
            note: note
        )
        do {
            let data = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(cp)
            try data.write(to: checkpointURL, options: .atomic)
        } catch {
            recordingNotice = "草稿写入失败，请检查储存空间，保持应用打开并尝试结束保存。"
        }
    }

    private func clearCheckpoint() {
        try? FileManager.default.removeItem(at: checkpointURL)
    }

    private func recoverPhoneCheckpointIfNeeded() {
        guard !isRecording, let cp = WalkCheckpoint.load(PhoneActiveCheckpoint.self, at: checkpointURL, onInvalid: {
            statusBanner = "上次草稿无法读取，已单独保留。可以开始新的散步。"
        }) else { return }
        guard cp.finishRequested == true || cp.accumulatedActiveSeconds >= 30 || !cp.events.isEmpty || cp.points.count >= 2 else {
            clearCheckpoint()
            return
        }
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        let recoveredID = cp.walkID
        guard let existingWalks = try? context.fetch(FetchDescriptor<WalkEntity>()) else { return }
        if existingWalks.contains(where: { $0.id == recoveredID }) {
            clearCheckpoint()
            return
        }
        let defaultWalker = fetchDefaultWalker(context: context)
        let thinned = GeoMath.thin(points: cp.points)
        let entity = WalkEntity(
            id: cp.walkID,
            startDate: cp.startDate,
            endDate: cp.savedAt ?? cp.startDate.addingTimeInterval(max(1, cp.accumulatedActiveSeconds)),
            activeSeconds: max(1, Int(cp.accumulatedActiveSeconds.rounded())),
            distanceMeters: cp.distanceMeters,
            source: .phone,
            walkerID: defaultWalker?.id,
            walkerName: defaultWalker?.name ?? "我",
            dogIDs: cp.dogIDs,
            note: cp.note ?? "应用意外中断后自动恢复保存",
            points: thinned,
            updatedAt: .now
        )
        guard storeWalk(entity, events: cp.events, in: context) != nil else {
            statusBanner = "恢复保存失败，已保留上次散步草稿。"
            return
        }
        clearCheckpoint()
        afterDataChanged(context: context)
        pendingRecoveredWalkCount += 1
        statusBanner = "已自动恢复上次意外中断的遛狗记录"
    }

    private func retryFailedWatchPackagesIfNeeded() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: watchRetryDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "dogwalk" {
            guard let data = try? Data(contentsOf: file) else { continue }
            if ingestWatchPackageData(data, persistOnFailure: false) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - 内部计时、Live Activity 与 MapKit 逆地理编码

    private func startTickTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecording else { break }
                if !self.isPaused, let resume = self.segmentResumeDate {
                    let now = Date()
                    self.activeElapsedSeconds = Int((self.accumulatedActiveSeconds + now.timeIntervalSince(resume)).rounded())
                    self.checkPuppyCapAlertIfNeeded()
                    if self.lastAutoEndCheckDate == nil || now.timeIntervalSince(self.lastAutoEndCheckDate!) >= 60 {
                        self.lastAutoEndCheckDate = now
                        self.checkAutoEndGuardIfNeeded()
                    }
                    // 仅在位移显著变化或满 30 秒时更新 Live Activity（走字由原生 Text(timerInterval:) 零功耗驱动）
                    let moved = abs(self.activeDistanceMeters - self.lastLiveActivityDistance) >= 30
                    let overdue = self.lastLiveActivityUpdateDate == nil || now.timeIntervalSince(self.lastLiveActivityUpdateDate!) >= 30
                    if self.lastCheckpointDate == nil || now.timeIntervalSince(self.lastCheckpointDate!) >= 30 {
                        self.lastCheckpointDate = now
                        self.saveCheckpoint()
                    }
                    if moved || overdue {
                        self.updateLiveActivity(force: false)
                    }
                }
            }
        }
    }

    private func checkPuppyCapAlertIfNeeded() {
        guard AppSettingsStore.shared.puppyCapAlertEnabled,
              !hasTriggeredPuppyCapAlert,
              let cap = activePuppyCapMinutes else { return }
        if case .exceeded = ExerciseGoalEngine.evaluateSessionCap(activeSeconds: activeElapsedSeconds, singleWalkCapMinutes: cap) {
            hasTriggeredPuppyCapAlert = true
            haptic(.warning)
            statusBanner = "已达 \(activeDogName) 幼犬单次建议上限（\(cap) 分钟），注意适时返程休息。"
            updateLiveActivity(force: true)
            Task {
                await ReminderService.shared.sendPuppyCapReachedNotification(dogName: activeDogName, capMinutes: cap)
            }
        }
    }

    private func checkAutoEndGuardIfNeeded() {
        guard AppSettingsStore.shared.autoEndGuardEnabled,
              !hasPromptedAutoEnd,
              activeSource == .phone,
              let startDate = activeStartDate else { return }
        let wallClock = Date().timeIntervalSince(startDate)
        if let reason = AutoEndDetector.evaluate(
            points: activePoints,
            wallClockElapsedSeconds: wallClock,
            activeElapsedSeconds: activeElapsedSeconds,
            homeCenter: AppSettingsStore.shared.homeCoordinate
        ) {
            hasPromptedAutoEnd = true
            autoEndSuggestion = reason
            haptic(.warning)
            Task {
                await ReminderService.shared.sendAutoEndSuggestionNotification(reason: reason)
            }
        }
    }

    private func appendLocation(_ location: CLLocation, startDate: Date) {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 65,
              location.timestamp >= startDate.addingTimeInterval(-5),
              abs(location.timestamp.timeIntervalSinceNow) <= 15 else { return }
        if let resumed = pauseIntervals.last?.end, location.timestamp < resumed { return }
        latestLocation = location
        let offset = max(0, location.timestamp.timeIntervalSince(startDate))
        let newPoint = RoutePoint(
            timestampOffsetSeconds: offset,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            altitude: location.verticalAccuracy >= 0 ? location.altitude : nil
        )
        if let prev = activePoints.last {
            let resumed = pauseIntervals.last?.end.timeIntervalSince(startDate)
            switch GeoMath.evaluateLiveStep(from: prev, to: newPoint, resumedAtOffset: resumed) {
            case .acceptAndAddDistance(let seg):
                activeDistanceMeters += seg
                activePoints.append(newPoint)
            case .acceptAsReanchor:
                activePoints.append(newPoint)
            case .reject:
                break
            }
        } else {
            activePoints.append(newPoint)
        }
        if activePoints.count % 10 == 0 {
            saveCheckpoint()
        }
    }

    private func resetActiveState() {
        if let confirmedWatchID { lastClosedWatchID = confirmedWatchID }
        confirmedWatchID = nil
        recordingNotice = nil
        isRecording = false
        isPaused = false
        activeWalkID = nil
        activeStartDate = nil
        activeElapsedSeconds = 0
        activeDistanceMeters = 0
        activeSource = .phone
        activeDogIDs = []
        activeDogName = "狗狗"
        activePuppyCapMinutes = nil
        activePoints = []
        activeEvents = []
        activeAverageHeartRate = nil
        hasTriggeredPuppyCapAlert = false
        hasPromptedAutoEnd = false
        autoEndSuggestion = nil
        accumulatedActiveSeconds = 0
        segmentResumeDate = nil
        pauseStartDate = nil
        pauseIntervals = []
        lastAutoEndCheckDate = nil
        lastLiveActivityUpdateDate = nil
        lastLiveActivityDistance = 0
        mirroredWorkoutSession = nil
    }

    private func startLiveActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              currentActivity == nil,
              let walkID = activeWalkID,
              let startDate = activeStartDate else { return }
        let attributes = DogWalkActivityAttributes(
            walkID: walkID,
            dogName: activeDogName,
            startDate: startDate,
            puppyCapMinutes: activePuppyCapMinutes
        )
        let state = makeActivityState()
        let stale = Date().addingTimeInterval(180)
        currentActivity = try? Activity.request(
            attributes: attributes,
            content: .init(state: state, staleDate: stale),
            pushType: nil
        )
        lastLiveActivityUpdateDate = .now
        lastLiveActivityDistance = activeDistanceMeters
    }

    private func updateLiveActivity(force: Bool) {
        guard let activityID = currentActivity?.id else { return }
        if !force, let last = lastLiveActivityUpdateDate, Date().timeIntervalSince(last) < 5 {
            return
        }
        lastLiveActivityUpdateDate = .now
        lastLiveActivityDistance = activeDistanceMeters
        let state = makeActivityState()
        let stale = isPaused ? nil : Date().addingTimeInterval(180)
        Task.detached {
            await Self.performLiveActivityUpdate(id: activityID, state: state, staleDate: stale)
        }
    }

    private func endLiveActivity() async {
        guard let activityID = currentActivity?.id else { return }
        let state = makeActivityState()
        self.currentActivity = nil
        await Self.performLiveActivityEnd(id: activityID, state: state)
    }

    private func cleanupOrphanLiveActivitiesIfIdle() async {
        guard !isRecording else { return }
        await Self.performOrphanLiveActivityCleanup()
    }

    nonisolated private static func performLiveActivityUpdate(
        id: String,
        state: DogWalkActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        if let activity = Activity<DogWalkActivityAttributes>.activities.first(where: { $0.id == id }) {
            await activity.update(.init(state: state, staleDate: staleDate))
        }
    }

    nonisolated private static func performLiveActivityEnd(
        id: String,
        state: DogWalkActivityAttributes.ContentState
    ) async {
        if let activity = Activity<DogWalkActivityAttributes>.activities.first(where: { $0.id == id }) {
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .immediate)
        }
    }

    nonisolated private static func performOrphanLiveActivityCleanup() async {
        for activity in Activity<DogWalkActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func makeActivityState() -> DogWalkActivityAttributes.ContentState {
        let overCap: Bool
        if let cap = activePuppyCapMinutes {
            overCap = activeElapsedSeconds >= cap * 60
        } else {
            overCap = false
        }
        let timerRef: Date? = isPaused ? nil : Date().addingTimeInterval(TimeInterval(-activeElapsedSeconds))
        return DogWalkActivityAttributes.ContentState(
            elapsedSeconds: activeElapsedSeconds,
            timerReferenceDate: timerRef,
            distanceMeters: activeDistanceMeters,
            isPaused: isPaused,
            peeCount: activeEvents.filter { $0.type == .pee }.count,
            poopCount: activeEvents.filter { $0.type == .poop }.count,
            isOverPuppyCap: overCap,
            sourceLabel: activeSource == .watch ? "Apple Watch" : "iPhone"
        )
    }

    /// 使用 iOS 26 原生 `MKReverseGeocodingRequest`（零弃用警告）。
    private func reverseGeocode(coordinate: GeoCoordinate) async -> (place: String?, city: String?) {
        let loc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: loc) else {
            return (nil, nil)
        }
        request.preferredLocale = ChineseFormat.locale
        guard let items = try? await request.mapItems, let first = items.first else {
            return (nil, nil)
        }
        let city = first.addressRepresentations?.cityName
        let place = first.name ?? first.address?.shortAddress
        return (place, city)
    }

    private func fetchDefaultWalker(context: ModelContext) -> WalkerEntity? {
        let walkers = (try? context.fetch(FetchDescriptor<WalkerEntity>())) ?? []
        return walkers.first { $0.isMe } ?? walkers.first
    }

    private func handleMirroredWorkoutSession(_ session: HKWorkoutSession) {
        // 若手机独立模式正在录制，不让远端会话强行覆写当前手机录制状态
        if isRecording && activeSource == .phone {
            logger.notice("Ignored mirrored Watch session while phone walk is active.")
            return
        }
        mirroredWorkoutSession = session
        session.delegate = self
        if !isRecording {
            activeSource = .watch
            activeStartDate = session.startDate ?? .now
            activeWalkID = activeWalkID ?? UUID()
            isRecording = true
            isPaused = (session.state == .paused)
            // 先预填当前选中狗名，收到 Watch 实时元数据后若名称变化可自动刷新
            let context = modelContext ?? DogWalkModelContainer.shared.mainContext
            let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
            if let dog = dogs.first(where: { $0.id == AppSettingsStore.shared.selectedDogID }) ?? dogs.first {
                activeDogIDs = [dog.id]
                activeDogName = dog.name
                activePuppyCapMinutes = ExerciseGoalEngine.guidance(for: dog.toDTO()).singleWalkCapMinutes
            }
            startLiveActivity()
        }
    }

    private func applyWatchLivePayload(_ payload: MirrorWalkLivePayload) async {
        guard payload.kind == .watchState else { return }
        // 防止正在进行手机独立模式遛狗时被远端消息劫持
        if isRecording && activeSource == .phone { return }

        if let wid = payload.walkID {
            if wid == lastClosedWatchID { return }
            if let confirmedWatchID, confirmedWatchID != wid {
                guard payload.state != "ended", let started = payload.startDate, started > (activeStartDate ?? .distantPast) else { return }
                activeEvents = []
                await endLiveActivity()
            }
        }
        if payload.state == "recording" || payload.state == "paused" {
            confirmedWatchID = payload.walkID ?? confirmedWatchID
            recordingNotice = nil
            isRecording = true
            isPaused = (payload.state == "paused")
            activeSource = .watch
            if let wid = payload.walkID { activeWalkID = wid }
            if let sd = payload.startDate { activeStartDate = sd }
            if let did = payload.dogID { activeDogIDs = [did] }
            if let name = payload.dogName, !name.isEmpty { activeDogName = name }
            if let cap = payload.puppyCapMinutes { activePuppyCapMinutes = cap > 0 ? cap : nil }
            if let elapsed = payload.elapsedSeconds { activeElapsedSeconds = elapsed }
            if let dist = payload.distanceMeters { activeDistanceMeters = dist }
            if let remoteEvents = payload.events {
                // 按 event.id 合并保留两端打点，不丢失手机侧尚未传到手表的新点
                let remoteIDs = Set(remoteEvents.map(\.id))
                let localOnly = activeEvents.filter { !remoteIDs.contains($0.id) }
                let confirmed = remoteEvents.map { remote -> WalkEventDTO in
                    var event = remote
                    event.reaction = SocialReaction.recorded(for: remote.type, choice: remote.reaction)
                    return event
                }
                if !localOnly.isEmpty { recordingNotice = "有记录等待手表确认，请在手表上核对。" }
                activeEvents = (confirmed + localOnly).sorted { $0.timestamp < $1.timestamp }
            }
            if activeStartDate == nil {
                activeStartDate = Date().addingTimeInterval(TimeInterval(-activeElapsedSeconds))
            }
            if activeWalkID == nil { activeWalkID = UUID() }
            if currentActivity == nil {
                startLiveActivity()
            } else {
                updateLiveActivity(force: true)
            }
        } else if payload.state == "ended" {
            guard activeSource == .watch, isRecording else { return }
            resetActiveState()
            await endLiveActivity()
            refreshWidgetSnapshot()
        }
    }

    private func sendCommandToWatch(_ payload: MirrorWalkLivePayload) {
        guard let encoded = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(payload) else { return }
        if let mirrored = mirroredWorkoutSession {
            Task {
                try? await mirrored.sendToRemoteWorkoutSession(data: encoded)
            }
        }
        if WCSession.isSupported(), WCSession.default.isReachable {
            WCSession.default.sendMessage(["mirrorPayload": encoded], replyHandler: nil, errorHandler: nil)
        }
    }

    private func registerDarwinCommandObserver() {
        let name = "com.yunxuanwu.dogwalk.pendingCommand" as CFString
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<WalkSessionManager>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    manager.processPendingWidgetCommands()
                }
            },
            name,
            nil,
            .deliverImmediately
        )
    }

    private func activateWatchConnectivity() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func syncDogsCatalogToWatch() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: false)

        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        struct DogPayload: Encodable {
            let id: UUID
            let name: String
            let puppyCapMinutes: Int
            let dailyGoalMinutes: Int
        }
        let dogPayloads = dogs.map { dog -> DogPayload in
            let guide = ExerciseGoalEngine.guidance(for: dog.toDTO())
            return DogPayload(
                id: dog.id,
                name: dog.name,
                puppyCapMinutes: guide.singleWalkCapMinutes ?? 0,
                dailyGoalMinutes: guide.dailyGoalMinutes
            )
        }

        var ctx: [String: Any] = [
            "selectedDogID": AppSettingsStore.shared.selectedDogIDString,
            "hkWriteMode": AppSettingsStore.shared.hkWriteMode.rawValue,
            "autoEndGuardEnabled": AppSettingsStore.shared.autoEndGuardEnabled,
            "puppyCapAlertEnabled": AppSettingsStore.shared.puppyCapAlertEnabled
        ]
        if let dogsData = try? encoder.encode(dogPayloads) {
            ctx["dogsJSON"] = dogsData
        }
        if let layoutData = try? encoder.encode(AppSettingsStore.shared.uiLayout.watchLayout) {
            ctx["watchLayoutJSON"] = layoutData
        }
        if let home = AppSettingsStore.shared.homeCoordinate {
            ctx["homeLat"] = home.latitude
            ctx["homeLon"] = home.longitude
            ctx["homeCleared"] = false
        } else {
            ctx["homeCleared"] = true
        }

        // 同步自定义社会化项标题→UUID 映射，确保手表置顶自定义项也能准确计入 SocialExposureEntity
        let socialItems = (try? context.fetch(FetchDescriptor<SocialItemEntity>())) ?? []
        let customMap = SocializationCatalog.watchCustomIDs(for: socialItems.map { $0.toDTO() })
        if let mapData = try? encoder.encode(customMap) {
            ctx["customSocialJSON"] = mapData
        }

        // 同步 iPhone 侧今日快照给手表表盘复杂功能
        let snap = WidgetWalkSnapshot.load()
        if let snapData = try? encoder.encode(snap) {
            ctx["phoneSnapshotJSON"] = snapData
        }

        do {
            try WCSession.default.updateApplicationContext(ctx)
        } catch {
            logger.error("updateApplicationContext failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    private func ingestWatchPackageData(_ data: Data, persistOnFailure: Bool) -> Bool {
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        do {
            let envelope = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
            let defaultWalker = fetchDefaultWalker(context: context)
            let importedWalkIDs = try TransferImportExportService.commitImportReturningWalkIDs(
                envelope: envelope,
                overrideDogIDs: nil,
                overrideWalker: defaultWalker,
                context: context
            )
            // A local-only Watch may have ended out of range. Its saved file is also a final acknowledgement.
            if activeSource == .watch, isRecording, let confirmedWatchID,
               envelope.walks.contains(where: { $0.id == confirmedWatchID && $0.source == .watch }) {
                let activityID = currentActivity?.id
                let finalState = makeActivityState()
                currentActivity = nil
                resetActiveState()
                if let activityID {
                    Task.detached {
                        await Self.performLiveActivityEnd(id: activityID, state: finalState)
                    }
                }
            }
            // 仅对本次新入库的记录串行节流补逆地理编码
            if !importedWalkIDs.isEmpty {
                Task { [weak self] in
                    guard let self else { return }
                    let allWalks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
                    let byID = Dictionary(allWalks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for wid in importedWalkIDs {
                        guard let entity = byID[wid], entity.placeName == nil, let first = entity.routePoints.first else { continue }
                        let (place, city) = await self.reverseGeocode(coordinate: GeoCoordinate(latitude: first.latitude, longitude: first.longitude))
                        entity.placeName = place
                        entity.cityName = city
                        entity.updatedAt = .now
                        PersistenceHelper.save(context)
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    self.afterDataChanged(context: context)
                }
            }
            lastWatchSyncMessage = importedWalkIDs.isEmpty ? "手表记录已去重同步" : "已从 Apple Watch 同步 \(importedWalkIDs.count) 条遛狗记录"
            afterDataChanged(context: context)
            return true
        } catch {
            logger.error("Failed to ingest watch package: \(error.localizedDescription, privacy: .public)")
            if persistOnFailure {
                let fallbackURL = watchRetryDirectory.appendingPathComponent("\(UUID().uuidString).dogwalk")
                do {
                    try data.write(to: fallbackURL, options: .atomic)
                } catch {
                    lastWatchSyncMessage = "手表记录保存失败，请检查储存空间。"
                    return false
                }
            }
            lastWatchSyncMessage = "解析手表记录失败（已暂存稍后重试）：\(error.localizedDescription)"
            return false
        }
    }

    private func haptic(_ style: HapticStyle) {
        switch style {
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    private enum HapticStyle {
        case light, medium, success, warning
    }
}

extension WalkSessionManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.locationAuthStatus = status
            // 修复首单 0 GPS 缺陷：授权通过后若手机正在录制，立刻启动定位采集
            if (status == .authorizedAlways || status == .authorizedWhenInUse) {
                if self.isRecording && self.activeSource == .phone && !self.isPaused {
                    self.enablePhoneLocationUpdatesIfAuthorized()
                }
                if self.pendingHomeCompletion != nil {
                    self.locationManager.requestLocation()
                }
            } else if status == .denied || status == .restricted, let cb = self.pendingHomeCompletion {
                self.pendingHomeCompletion = nil
                cb(nil, "定位权限未开启，请前往系统设置允许定位后重试。")
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.latestLocation = latest
            if let cb = self.pendingHomeCompletion {
                self.pendingHomeCompletion = nil
                let coord = GeoCoordinate(latitude: latest.coordinate.latitude, longitude: latest.coordinate.longitude)
                Task {
                    let (place, city) = await self.reverseGeocode(coordinate: coord)
                    let label = [city, place].compactMap { $0 }.joined(separator: " · ")
                    cb(coord, label.isEmpty ? "当前位置" : label)
                }
            }
            if self.isRecording, !self.isPaused, self.activeSource == .phone, let startDate = self.activeStartDate {
                for loc in locations {
                    self.appendLocation(loc, startDate: startDate)
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor in
            self.lastLocationErrorDate = .now
            if let cb = self.pendingHomeCompletion {
                self.pendingHomeCompletion = nil
                cb(nil, "获取当前位置失败：\(msg)")
            } else {
                self.statusBanner = "定位暂不可用：\(msg)"
            }
        }
    }
}

extension WalkSessionManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.activeSource == .watch, self.mirroredWorkoutSession === workoutSession else { return }
            switch toState {
            case .paused:
                self.isPaused = true
                self.updateLiveActivity(force: true)
            case .running:
                self.isPaused = false
                self.updateLiveActivity(force: true)
            case .ended, .stopped:
                self.resetActiveState()
                await self.endLiveActivity()
                self.refreshWidgetSnapshot()
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.logger.error("Mirrored HKWorkoutSession error: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        let payloads = data
        Task { @MainActor in
            let decoder = DogWalkJSON.makeDecoder()
            for item in payloads {
                if let decoded = try? decoder.decode(MirrorWalkLivePayload.self, from: item) {
                    await self.applyWatchLivePayload(decoded)
                }
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in
            self.logger.notice("Mirrored Watch session disconnected: \(error?.localizedDescription ?? "none", privacy: .public)")
        }
    }
}

extension WalkSessionManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.isWatchPaired = paired
            self.isWatchAppInstalled = installed
            self.isWatchReachable = reachable
            self.syncDogsCatalogToWatch()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.isWatchPaired = paired
            self.isWatchAppInstalled = installed
            self.isWatchReachable = reachable
            if paired && installed {
                self.syncDogsCatalogToWatch()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isWatchReachable = reachable
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let mirrorData = message["mirrorPayload"] as? Data
        Task { @MainActor in
            if let mirrorData,
               let decoded = try? DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: mirrorData) {
                await self.applyWatchLivePayload(decoded)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo["endedWalk"] as? Data,
              let state = try? DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: data),
              state.state == "ended", let endedID = state.walkID else { return }
        Task { @MainActor in
            guard self.confirmedWatchID == endedID else { return }
            await self.applyWatchLivePayload(state)
        }
    }

    /// 接收 Apple Watch 结束后通过 transferFile 传来的完整遛狗记录包（含轨迹与事件）。
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let data = try? Data(contentsOf: file.fileURL) else { return }
        Task { @MainActor in
            self.ingestWatchPackageData(data, persistOnFailure: true)
        }
    }
}
