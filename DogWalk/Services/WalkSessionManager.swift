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
    var stepCount: Int?
    var estimatedDistance: Bool?
    let points: [RoutePoint]
    let events: [WalkEventDTO]
    var savedAt: Date?
    var collarSID: UInt32?
    var collarDevice: String?
    var sportRecording: Bool?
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
    var stepCount: Int?
    var estimatedDistance = false
    private let meter = WalkingMeter()
    private var finishingPhone = false
    private var remoteGate = RemoteActionGate()
    var motionDenied: Bool { activeSource == .phone && meter.denied }
    var activeSource: WalkSource = .phone
    var activeDogIDs: [UUID] = []
    var activeDogName: String = "狗狗"
    var activePuppyCapMinutes: Int?
    var activePoints: [RoutePoint] = []
    var activeDogPoints: [RoutePoint] = []
    var activeDogDistanceMeters: Double = 0
    var activeCollarSessionID: UInt32?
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

    private var sportRecording = false
    private var sportRoute = SportRoute()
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
        sportRecording = AppSettingsStore.shared.sportRecording
        sportRoute = SportRoute()
        locationManager.distanceFilter = sportRecording ? kCLDistanceFilterNone : 4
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
        remoteGate = RemoteActionGate()
        meter.reset()
        stepCount = nil
        estimatedDistance = false
        meter.onChange = { [weak self] reading in
            guard let self, self.activeWalkID == walkID else { return }
            self.activeDistanceMeters = reading.distance
            self.stepCount = reading.steps
            self.estimatedDistance = reading.estimated
        }
        meter.resume(at: now)
        activeDogIDs = owner.map { [$0.id] } ?? dogIDs
        activeDogName = owner?.name ?? dogName
        activePuppyCapMinutes = puppyCapMinutes
        activePoints = []
        activeDogPoints = []
        activeDogDistanceMeters = 0
        activeCollarSessionID = nil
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

        engageCollarIfNeeded(walkID: walkID)

        setWatchAssistance(true)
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
        guard !finishingPhone, isRecording else { return }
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
        if isPaused { meter.pause(at: now) } else { meter.resume(at: now) }
        activeElapsedSeconds = Int(accumulatedActiveSeconds.rounded())
        setWatchAssistance(!isPaused)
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

        guard !finishingPhone else { return nil }
        finishingPhone = true
        defer { finishingPhone = false }
        let endDate = Date()
        if !isPaused, let resume = segmentResumeDate {
            accumulatedActiveSeconds += endDate.timeIntervalSince(resume)
        } else if isPaused, let pauseStart = pauseStartDate {
            pauseIntervals.append(DateInterval(start: pauseStart, end: endDate))
        }
        let finalSeconds = max(1, Int(accumulatedActiveSeconds.rounded()))
        segmentResumeDate = nil
        isPaused = true
        pauseStartDate = endDate
        activeElapsedSeconds = finalSeconds
        saveCheckpoint(finishRequested: true, note: note)
        await flushWatchMetricsBeforeFinish(walkID: walkID)
        await meter.finish(at: endDate)
        let fusion = phoneRoute(start: startDate)
        let thinnedPoints = fusion.points
        let rawDogPoints = activeCollarSessionID == nil ? [] : activeDogPoints
        let thinnedDogPoints = GeoMath.thin(points: rawDogPoints, minDistanceMeters: 2.0, minIntervalSeconds: 1.0)
        let dogDistanceSnapshot: Double? = {
            let dist = activeCollarSessionID == nil ? 0 : activeDogDistanceMeters
            return dist > 0 ? dist : nil
        }()
        let collarSessionSnapshot = activeCollarSessionID
        // Recomputing from the flattened points would count motion during pauses.
        let finalDistance = activeDistanceMeters
        let eventsSnapshot = activeEvents
        let dogsSnapshot = activeDogIDs
        let hrSnapshot = watchSessionAverageHeartRate ?? activeAverageHeartRate
        let energySnapshot = watchEnergy.increments
        let pausesSnapshot = pauseIntervals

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
            dogPoints: thinnedDogPoints.isEmpty ? nil : thinnedDogPoints,
            dogDistanceMeters: dogDistanceSnapshot,
            dogActivity: nil,
            collarSessionID: nil,
            updatedAt: .now
        )
        guard storeWalk(entity, events: eventsSnapshot, localHeartRate: hrSnapshot, fusedFixes: fusion.used,
                        steps: stepCount, estimated: estimatedDistance, in: context) != nil else {
            recordingNotice = "保存失败，已暂停。请检查剩余空间，再点「结束保存」。"
            statusBanner = recordingNotice
            setWatchAssistance(false)
            startTickTimer()
            updateLiveActivity(force: true)
            return nil
        }
        setWatchAssistance(false, ended: true)
        if collarSessionSnapshot != nil {
            CollarBLEManager.shared.stopCollarWalkAndSync(walkID: walkID)
        }
        clearCheckpoint()
        resetActiveState()
        statusBanner = "已保存这次散步 · " + ChineseFormat.duration(TimeInterval(finalSeconds))
        if CollarBLEManager.shared.trackStopConfirmation(for: walkID) {
            statusBanner = CollarBLEManager.awaitingStopMessage
        }
        afterDataChanged(context: context)
        haptic(.success)
        await endLiveActivity()

        // 异步补全逆地理地名与 Apple 健康写入并回填（重新在主上下文按 walkID 查询，避免覆盖用户已编辑或已删除记录）
        let writeMode = AppSettingsStore.shared.hkWriteMode
        let container = context.container
        if writeMode != .localOnly {
            Task {
                var complete = false
                if let hkID = await HealthKitManager.shared.saveWalkToHealthKit(
                    walkID: walkID,
                    dogIDs: dogsSnapshot,
                    startDate: startDate,
                    endDate: endDate,
                    distanceMeters: finalDistance,
                    points: thinnedPoints,
                    pauseIntervals: pausesSnapshot,
                    liveEnergy: energySnapshot,
                    energyCoverage: { complete = $0 },
                    writeMode: writeMode
                ) {
                    // Apple 健康训练 UUID 仅写入本机专属健康存储区，不写入 CloudKit 同步记录。
                    let linkContext = ModelContext(container)
                    linkContext.autosaveEnabled = false
                    LocalHealthBoundary.upsertLink(walkID: walkID, hkWorkoutID: hkID, in: linkContext)
                    LocalHealthBoundary.link(for: walkID, in: linkContext)?.energyIncomplete = !complete
                    PersistenceHelper.save(linkContext)
                }
                // Always reconcile with HealthKit after saving so HR aligns with Apple Fitness.
                let local = ModelContext(container)
                local.autosaveEnabled = false
                if let saved = try? local.fetch(FetchDescriptor<WalkEntity>()).first(where: { $0.id == walkID }) {
                    _ = await HealthKitManager.shared.recoverWatchPulse(for: saved, in: local)
                }
            }
        }
        Task { [weak self] in
            guard let self else { return }
            if !thinnedPoints.isEmpty {
                let (placeName, cityName) = await Self.walkPlace(thinnedPoints)
                if placeName != nil || cityName != nil {
                    let bgContext = ModelContext(container)
                    bgContext.autosaveEnabled = false
                    if let walks = try? bgContext.fetch(FetchDescriptor<WalkEntity>()),
                       let latest = walks.first(where: { $0.id == walkID }),
                       latest.placeName == nil, latest.placeEdited != true {
                        latest.placeName = placeName
                        latest.cityName = latest.cityName ?? cityName
                        latest.updatedAt = .now
                        if PersistenceHelper.save(bgContext) {
                            self.afterDataChanged(context: context)
                        }
                    }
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
        fusedFixes: Int? = nil,
        steps: Int?, estimated: Bool?,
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
            stepCount: steps, estimatedDistance: estimated,
            recordedHere: true, helperAttempted: triedWatchGPS,
            helperFixes: triedWatchGPS ? watchBuffer.count : nil, fusedFixes: triedWatchGPS ? fusedFixes : nil,
            watchPulseCount: watchPulse.count > 0 ? watchPulse.count : nil,
            pauses: fusedFixes == nil ? nil : pauseIntervals,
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
        guard isRecording, !finishingPhone else { return }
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
        setWatchAssistance(false, ended: true)
        CollarBLEManager.shared.cancelCollarWalk()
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
        firstDogName: String = "",
        eventID: UUID = UUID(),
        timestamp: Date = .now
    ) -> WalkEventDTO? {
        guard !finishingPhone else { return nil }
        if isRecording, let prior = activeEvents.first(where: { $0.id == eventID }) {
            if activeSource == .watch, canSendWatchCommand {
                sendCommandToWatch(MirrorWalkLivePayload(kind: .phoneCommand, walkID: confirmedWatchID,
                                                        command: .logEvent, singleEvent: prior.forCompanion))
            }
            return prior
        }
        if isRecording, activeSource == .watch, !canSendWatchCommand {
            recordingNotice = "手表暂时无法连接，这次没记上。请在手表上记录。"
            statusBanner = recordingNotice
            return nil
        }
        if isRecording, let dogID, !activeDogIDs.contains(dogID) {
            statusBanner = "正在为\(activeDogName)记录，这次打点没有保存。请切回本次遛狗的狗狗。"
            return nil
        }
        let loc: CLLocation? = {
            guard isRecording, !isPaused, activeSource == .phone, abs(timestamp.timeIntervalSinceNow) <= 5,
                  [.authorizedWhenInUse, .authorizedAlways].contains(locationManager.authorizationStatus),
                  let fix = latestLocation ?? locationManager.location,
                  WalkEventLocation.usable(fix.timestamp, accuracy: fix.horizontalAccuracy, since: segmentResumeDate) else { return nil }
            return fix
        }()
        let resolvedDogID = isRecording ? (dogID ?? activeDogIDs.first) : (dogID ?? firstDog(name: firstDogName)?.id)
        guard isRecording || resolvedDogID != nil else {
            statusBanner = "暂时无法保存狗狗档案，请稍后重试。"
            return nil
        }

        let event = WalkEventDTO(
            id: eventID,
            walkID: isRecording ? activeWalkID : nil,
            type: type,
            timestamp: timestamp,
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
            if activeSource == .phone { sendWatchLease(force: true) }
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
        let commands = PendingWalkCommand.dequeueAll(clear: false)
        guard !commands.isEmpty else { return }

        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let targetDog = dogs.first { $0.id == AppSettingsStore.shared.selectedDogID } ?? dogs.first
        guard let events = try? context.fetch(FetchDescriptor<WalkEventEntity>()) else { return }
        var storedIDs = Set(events.map(\.id))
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
                if isRecording { PendingWalkCommand.acknowledge(cmd.id) }
            case .logPee, .logPoop:
                let id = cmd.id
                let type: WalkEventType = cmd.action == .logPee ? .pee : .poop
                if storedIDs.contains(id) { PendingWalkCommand.acknowledge(id); continue }
                if let bound = cmd.walkID, bound != activeWalkID {
                    // A suspended widget may wake us after save or during the next walk.
                    guard let saved = try? context.fetch(FetchDescriptor<WalkEntity>()).first(where: { $0.id == bound }),
                          let dog = cmd.dogID ?? saved.dogIDs.first, saved.dogIDs.contains(dog),
                          cmd.createdAt >= saved.startDate.addingTimeInterval(-1),
                          cmd.createdAt <= saved.endDate.addingTimeInterval(1) else { continue }
                    let writer = ModelContext(context.container)
                    writer.autosaveEnabled = false
                    writer.insert(WalkEventEntity(id: id, walkID: bound, type: type, timestamp: cmd.createdAt,
                                                  stoolScore: cmd.stoolScore, dogID: dog, note: cmd.note))
                    guard PersistenceHelper.save(writer) else { continue }
                    storedIDs.insert(id)
                    PendingWalkCommand.acknowledge(id)
                    afterDataChanged(context: context)
                    continue
                }
                if isRecording, let start = activeStartDate, cmd.createdAt < start.addingTimeInterval(-1) {
                    statusBanner = "有更早的随手记，将在本趟结束后处理。"
                    continue
                }
                if let dog = cmd.dogID, isRecording && !activeDogIDs.contains(dog) {
                    statusBanner = "这次打点指定了其他狗狗，未加入本趟。"
                    PendingWalkCommand.acknowledge(id)
                    continue
                }
                guard logQuickEvent(type: type, stoolScore: cmd.stoolScore,
                                    dogID: cmd.dogID ?? (isRecording ? nil : targetDog?.id),
                                    note: cmd.note, eventID: id, timestamp: cmd.createdAt) != nil else { continue }
                if isRecording {
                    if activeSource == .watch { continue } // wait for watch echo or saved package
                    guard saveCheckpoint() else { continue }
                    refreshWidgetSnapshot(context: context)
                }
                storedIDs.insert(id)
                PendingWalkCommand.acknowledge(id)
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
        let selected = isRecording ? activeDogIDs.first : AppSettingsStore.shared.selectedDogID
        let activeDog = dogs.first { $0.id == selected } ?? dogs.first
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
        func lastEvent(_ type: WalkEventType) -> Date? {
            let saved = dogEvents.lazy.filter { $0.type == type }.map(\.timestamp).max()
            let live = activeEvents.lazy.filter { $0.dogID == activeDogID && $0.type == type }.map(\.timestamp).max()
            return [saved, live].compactMap { $0 }.max()
        }
        let lastPoop = lastEvent(.poop)
        let lastPee = lastEvent(.pee)

        var snapshot = WidgetWalkSnapshot(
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
        snapshot.currentWalkID = isRecording ? activeWalkID : nil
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

    @discardableResult
    private func saveCheckpoint(finishRequested: Bool = false, note: String? = nil) -> Bool {
        guard isRecording, activeSource == .phone, let walkID = activeWalkID, let startDate = activeStartDate else { return false }
        let acc = isPaused ? accumulatedActiveSeconds : (accumulatedActiveSeconds + (segmentResumeDate.map { Date().timeIntervalSince($0) } ?? 0))
        let cp = PhoneActiveCheckpoint(
            walkID: walkID,
            startDate: startDate,
            dogIDs: activeDogIDs,
            dogName: activeDogName,
            puppyCapMinutes: activePuppyCapMinutes,
            accumulatedActiveSeconds: acc,
            distanceMeters: activeDistanceMeters,
            stepCount: stepCount, estimatedDistance: estimatedDistance,
            points: activePoints,
            events: activeEvents,
            savedAt: .now,
            collarSID: activeCollarSessionID,
            collarDevice: AppSettingsStore.shared.pairedCollarPeripheralID,
            sportRecording: sportRecording,
            finishRequested: finishRequested,
            note: note
        )
        do {
            let data = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(cp)
            try data.write(to: checkpointURL, options: .atomic)
            return true
        } catch {
            recordingNotice = "草稿写入失败，请检查储存空间，保持应用打开并尝试结束保存。"
            return false
        }
    }

    private func clearCheckpoint() {
        try? FileManager.default.removeItem(at: checkpointURL)
    }

    private func recoverPhoneCheckpointIfNeeded() {
        guard !isRecording, let cp = WalkCheckpoint.load(PhoneActiveCheckpoint.self, at: checkpointURL, onInvalid: {
            statusBanner = "上次草稿无法读取，已单独保留。可以开始新的散步。"
        }) else { return }
        func finishCollar(discard: Bool = false) {
            guard let sid = cp.collarSID, let device = cp.collarDevice,
                  device == AppSettingsStore.shared.pairedCollarPeripheralID else { return }
            CollarBLEManager.shared.queueStop(sid, walkID: cp.walkID, discard: discard)
        }
        guard cp.finishRequested == true || cp.accumulatedActiveSeconds >= 30 || !cp.events.isEmpty || cp.points.count >= 2 else {
            finishCollar(discard: true)
            clearCheckpoint()
            return
        }
        let context = modelContext ?? DogWalkModelContainer.shared.mainContext
        let recoveredID = cp.walkID
        guard let existingWalks = try? context.fetch(FetchDescriptor<WalkEntity>()) else { return }
        if existingWalks.contains(where: { $0.id == recoveredID }) {
            finishCollar()
            clearCheckpoint()
            return
        }
        let defaultWalker = fetchDefaultWalker(context: context)
        let thinned = cp.sportRecording == true ? cp.points : GeoMath.thin(points: cp.points)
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
        guard storeWalk(entity, events: cp.events, steps: cp.stepCount, estimated: cp.estimatedDistance, in: context) != nil else {
            statusBanner = "恢复保存失败，已保留上次散步草稿。"
            return
        }
        finishCollar()
        clearCheckpoint()
        afterDataChanged(context: context)
        pendingRecoveredWalkCount += 1
        statusBanner = "已自动恢复上次意外中断的遛狗记录"
    }

    private(set) var pendingWatchReviews: [UUID: Date] = [:]

    private func acknowledgeWatchFile(_ id: UUID) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo(["walkReceipt": id.uuidString])
    }

    func resolveWatchReview(_ id: UUID, keepBoth: Bool) {
        let file = watchRetryDirectory.appendingPathComponent(id.uuidString + ".review")
        if keepBoth {
            guard let data = try? Data(contentsOf: file),
                  ingestWatchPackageData(data, persistOnFailure: false, keepBoth: true) else { return }
        }
        do {
            try FileManager.default.removeItem(at: file)
            pendingWatchReviews[id] = nil
            if !keepBoth { lastWatchSyncMessage = "已保留原记录。" }
        } catch { lastWatchSyncMessage = "未能更新待核对记录，请重试。" }
    }

    private func retryFailedWatchPackagesIfNeeded() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: watchRetryDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "review" {
            if let data = try? Data(contentsOf: file),
               let packet = try? DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data),
               let walk = packet.walks.first { pendingWatchReviews[walk.id] = walk.startDate }
        }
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
                if self.isPaused { self.sendWatchLease() }
                if !self.isPaused, let resume = self.segmentResumeDate {
                    let now = Date()
                    self.activeElapsedSeconds = Int((self.accumulatedActiveSeconds + now.timeIntervalSince(resume)).rounded())
                    self.sendWatchLease()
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
        var delta = 0.0
        if sportRecording {
            guard let meters = sportRoute.accept(newPoint, after: activePoints.last,
                resumedAt: pauseIntervals.last?.end.timeIntervalSince(startDate), speed: location.speed) else { return }
            delta = meters
            activePoints.append(newPoint)
        } else if let prev = activePoints.last {
            let resumed = pauseIntervals.last?.end.timeIntervalSince(startDate)
            switch GeoMath.evaluateLiveStep(from: prev, to: newPoint, resumedAtOffset: resumed) {
            case .acceptAndAddDistance(let seg):
                delta = seg
                activePoints.append(newPoint)
            case .acceptAsReanchor:
                activePoints.append(newPoint)
            case .reject:
                return
            }
        } else {
            activePoints.append(newPoint)
        }
        meter.fix(at: max(startDate, location.timestamp), meters: delta, accuracy: location.horizontalAccuracy,
                  coordinate: GeoCoordinate(latitude: newPoint.latitude, longitude: newPoint.longitude))
        if activePoints.count % 10 == 0 {
            saveCheckpoint()
        }
    }

    private func engageCollarIfNeeded(walkID: UUID) {
        let collar = CollarBLEManager.shared
        guard activeCollarSessionID == nil, isRecording, !isPaused, activeWalkID == walkID,
              !activeDogIDs.isEmpty, collar.shouldAutoEngageForWalk(dogIDs: activeDogIDs) else { return }
        let sid = WatchCollarLink.sessionID(walkID)
        if activeSource == .watch {
            collar.rememberWatchWalk(walkID, device: AppSettingsStore.shared.pairedCollarPeripheralID)
        }
        activeCollarSessionID = sid
        let coordinate = (latestLocation ?? locationManager.location).map {
            GeoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
        collar.startCollarWalk(sessionID: sid, walkID: walkID, approxCoordinate: coordinate)
    }

    private func endWatchCollar(discard: Bool = false) {
        guard activeSource == .watch, let id = confirmedWatchID, activeCollarSessionID != nil else { return }
        CollarBLEManager.shared.stopCollarWalkAndSync(walkID: id, discard: discard)
        activeCollarSessionID = nil
        activeDogPoints = []
        activeDogDistanceMeters = 0
    }

    func ingestLiveCollarUpdate(points: [RoutePoint], distanceMeters: Double) {
        guard isRecording else { return }
        activeDogPoints = points
        activeDogDistanceMeters = distanceMeters
    }

    private func resetActiveState() {
        endWatchCollar()
        meter.reset()
        stepCount = nil
        estimatedDistance = false
        watchPulse = WalkPulseAverage()
        watchSessionAverageHeartRate = nil
        watchEnergy = WalkEnergy()
        watchBuffer = []
        triedWatchGPS = false
        watchSegment = nil
        bufferFamily = .unknown
        stopAssisting()
        locationManager.distanceFilter = 4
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
        activeDogPoints = []
        activeDogDistanceMeters = 0
        activeCollarSessionID = nil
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

    static func walkPlace(_ points: [RoutePoint], speedLimit: Double = 5) async -> (String?, String?) {
        var names = [String]()
        var city: String?
        for point in WalkNaming.anchors(points, speedLimit: speedLimit) {
            guard !Task.isCancelled else { return (nil, nil) }
            let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
            guard let request = MKReverseGeocodingRequest(location: location) else { continue }
            request.preferredLocale = ChineseFormat.locale
            guard let item = try? await request.mapItems.first else { continue }
            city = city ?? item.addressRepresentations?.cityName
            if let name = item.name, item.pointOfInterestCategory != nil ||
                ["公园", "绿地", "广场", "湿地", "植物园", "景区"].contains(where: name.hasSuffix) {
                names.append(name)
                if let place = WalkNaming.agreedPlace(names) { return (place, city) }
            }
        }
        return (nil, city)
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

    // iPhone owns this walk. A live lease is renewed every five seconds. Never
    // queue a start command or allow a late reply to start a second workout.
    private(set) var watchFamily = WatchFamily.unknown
    private var watchPulse = WalkPulseAverage()
    private var watchSessionAverageHeartRate: Double?
    private var watchBuffer: [RoutePoint] = []
    private var watchSegment: SportLease?
    private var bufferFamily = WatchFamily.unknown
    private var launchAttempts = WatchLaunchAttempts()
    private var watchEnergy = WalkEnergy()
    private var triedWatchGPS = false
    private var watchNeedsPermission = false
    private var launchError = false
    private var watchLocked = false
    private var activeLeaseContextData: Data?

    var watchAssistanceNotice: String? {
        guard activeSource == .phone, !isPaused, isWatchPaired else { return nil }
        if !isWatchAppInstalled { return sportRecording ? "Apple Watch 未安装带狗去" : nil }
        if watchNeedsPermission { return "请在 Apple Watch 上允许体能训练" }
        if let reply = launchAttempts.lastReply, -reply.timeIntervalSinceNow <= 25 {
            guard sportRecording else { return nil }
            if watchSegment?.heartMode == .localOnly { return "Apple Watch 已联动 · 健康写入已关闭" }
            return activeAverageHeartRate == nil ? "Apple Watch 已响应 · 等待心率" : nil
        }
        if watchLocked {
            return "Apple Watch 已锁屏，解锁后将自动联动。手机仍在记录。"
        }
        guard sportRecording else { return nil }
        if launchError || activeElapsedSeconds >= 20 {
            return "Apple Watch 暂未响应，请在手表打开带狗去。手机仍在记录。"
        }
        return "正在连接 Apple Watch…"
    }
    private var lastLeaseSent = Date.distantPast

    private func buildWatchLease(segment: SportLease, ended: Bool = false,
                                 acknowledgement: UUID? = nil, feedback: String? = nil) -> SportLease {
        var lease = SportLease(id: segment.id, start: segment.start, running: segment.running && sportRecording)
        var state = MirrorWalkLivePayload(
            kind: .watchState, walkID: segment.id, state: ended ? "ended" : (isPaused ? "paused" : "recording"),
            elapsedSeconds: activeElapsedSeconds, distanceMeters: activeDistanceMeters,
            dogID: activeDogIDs.first, dogName: activeDogName, puppyCapMinutes: activePuppyCapMinutes,
            events: activeEvents.map(\.forCompanion))
        state.stepCount = stepCount
        state.estimatedDistance = estimatedDistance
        state.sportRecording = sportRecording
        lease.heartMode = segment.heartMode
        lease.phoneState = state
        lease.acknowledgement = acknowledgement
        lease.feedback = feedback
        return lease
    }

    private func setWatchAssistance(_ running: Bool, ended: Bool = false) {
        guard activeSource == .phone, let id = activeWalkID, let start = activeStartDate else { return }
        watchSegment = SportLease(id: id, start: start, running: running)
        watchSegment?.heartMode = AppSettingsStore.shared.hkWriteMode
        launchAttempts = WatchLaunchAttempts()
        launchError = false
        watchLocked = false
        watchNeedsPermission = false
        if let segment = watchSegment,
           let data = try? JSONEncoder().encode(buildWatchLease(segment: segment, ended: ended)) {
            activeLeaseContextData = data
            // Publish the transition into applicationContext BEFORE waking the watch so
            // a background-launched Watch App can read it even while WCSession.isReachable is false.
            syncDogsCatalogToWatch()
        }
        sendWatchLease(force: true, ended: ended)
    }

    private func triggerWatchWakeIfNeeded(for segment: SportLease, reachable: Bool) {
        guard AppSettingsStore.shared.hkWriteMode != .localOnly,
              launchAttempts.shouldWake(for: segment, reachable: reachable) else { return }
        if sportRecording { triedWatchGPS = true }
        Task { [weak self] in
            guard let self, self.watchSegment?.issued == segment.issued, !self.isPaused else { return }
            let outcome = await HealthKitManager.shared.wakeWatch(mode: AppSettingsStore.shared.hkWriteMode)
            guard self.watchSegment?.issued == segment.issued else { return }
            switch outcome {
            case .launched:
                self.watchLocked = false
                self.launchError = false
                if WCSession.default.isReachable { self.sendWatchLease(force: true) }
            case .locked:
                self.watchLocked = true
                self.launchError = false
            case .unavailable, .failed:
                self.watchLocked = false
                self.launchError = true
            }
        }
    }

    private func sendWatchLease(force: Bool = false, ended: Bool = false,
                                acknowledgement: UUID? = nil, feedback: String? = nil) {
        guard let segment = watchSegment, segment.id == activeWalkID, activeSource == .phone,
              WCSession.isSupported(), WCSession.default.activationState == .activated,
              isWatchPaired, isWatchAppInstalled else { return }
        if !force && Date.now.timeIntervalSince(lastLeaseSent) < 5 { return }
        lastLeaseSent = .now
        let reachable = WCSession.default.isReachable
        let lease = buildWatchLease(segment: segment, ended: ended, acknowledgement: acknowledgement, feedback: feedback)
        if reachable {
            if sportRecording && segment.running && !ended { triedWatchGPS = true }
            if let data = try? JSONEncoder().encode(lease) {
                let segIssued = segment.issued
                WCSession.default.sendMessage(["sportLease": data], replyHandler: nil) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, !ended, !self.isPaused,
                              let current = self.watchSegment, current.issued == segIssued else { return }
                        // Delivery failed despite cached isReachable=true: immediately wake Watch via HealthKit.
                        self.launchAttempts.resetCooldownForRecovery()
                        self.triggerWatchWakeIfNeeded(for: current, reachable: false)
                    }
                }
            }
        }
        if !ended {
            triggerWatchWakeIfNeeded(for: segment, reachable: reachable)
        }
    }

    private func applyWatchAction(_ action: WatchRemoteAction) async {
        guard isRecording, activeSource == .phone, !finishingPhone, let id = activeWalkID,
              remoteGate.accept(action, walkID: id) else { return }
        let feedback: String
        switch action.command {
        case .togglePause:
            if action.pauseRequested != isPaused { togglePause() }
            feedback = isPaused ? "已暂停" : "已继续"
        case .logEvent:
            guard let event = action.event,
                  logQuickEvent(type: event.type, stoolScore: event.stoolScore,
                                socialItemID: event.socialItemID, reaction: event.reaction, note: event.note) != nil else { return }
            feedback = "已记：" + event.type.displayName
        case .endWalk:
            if await finishWalk() != nil { return }
            feedback = "保存失败，请在手机重试"
        case .discardWalk:
            return // A phone-owned walk may only be discarded on the phone.
        }
        guard activeWalkID == id else { return }
        sendWatchLease(force: true, acknowledgement: action.id, feedback: feedback)
    }

    private func flushWatchMetricsBeforeFinish(walkID: UUID) async {
        guard activeSource == .phone, AppSettingsStore.shared.hkWriteMode != .localOnly,
              let segment = watchSegment, segment.id == walkID,
              WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        let replyData: Data? = await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            @Sendable func finish(_ data: Data?) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: data) }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                finish(nil)
            }
            WCSession.default.sendMessage(["sportFlush": walkID.uuidString], replyHandler: { reply in
                finish(reply["sportBatch"] as? Data)
            }, errorHandler: { _ in
                finish(nil)
            })
        }
        guard let replyData, let batch = try? JSONDecoder().decode(SportFixBatch.self, from: replyData) else { return }
        // Ingest final flushed batch even though finishWalk already set isPaused=true.
        ingestWatchBatch(batch, segment: segment, allowPausedFlush: true)
    }

    private func receiveWatchBatch(_ batch: SportFixBatch) {
        guard isRecording, !isPaused, activeSource == .phone,
              let segment = watchSegment, segment.id == activeWalkID, batch.id == segment.id else { return }
        ingestWatchBatch(batch, segment: segment, allowPausedFlush: false)
    }

    private func ingestWatchBatch(_ batch: SportFixBatch, segment: SportLease, allowPausedFlush: Bool) {
        guard batch.id == segment.id else { return }
        launchAttempts.received()
        watchLocked = false
        launchError = false
        watchNeedsPermission = batch.needsWorkoutAuthorization == true
        watchFamily = batch.family
        if sportRecording {
            bufferFamily = batch.family
            batch.append(to: &watchBuffer, lease: segment)
        }
        if AppSettingsStore.shared.hkWriteMode != .localOnly {
            var activeSegment = segment
            if allowPausedFlush {
                // Preserve segment.issued while allowing the final pre-stop flush to ingest.
                var flushed = SportLease(id: segment.id, start: segment.start, issued: segment.issued, running: true)
                flushed.heartMode = segment.heartMode
                activeSegment = flushed
            }
            watchPulse.ingest(batch, lease: activeSegment)
            watchEnergy.ingest(batch, lease: activeSegment)
            if let sessionAvg = batch.sessionAverageHeartRate, (20...300).contains(sessionAvg) {
                watchSessionAverageHeartRate = sessionAvg
                activeAverageHeartRate = sessionAvg
            } else if let mean = watchPulse.mean {
                activeAverageHeartRate = mean
            }
        }
    }

    private func phoneRoute(start: Date) -> (points: [RoutePoint], used: Int) {
        guard sportRecording else { return (GeoMath.thin(points: activePoints), 0) }
        let boundaries = pauseIntervals.flatMap { [$0.start.timeIntervalSince(start), $0.end.timeIntervalSince(start)] }
        return SportRoute.fusion(watch: watchBuffer, phone: activePoints, breaks: boundaries,
                                family: bufferFamily, watchOwnsWalk: false)
    }

    private struct WatchAssist {
        var family = WatchFamily.unknown
        var watchBreaks: [Double] = []
        let id: UUID
        let start: Date
        var points: [RoutePoint] = []
        var breaks: [Double] = []
        var sampler = SportRoute()
        var lastSignal: Date
        var runningSince: Date?
    }
    var recordingSourceTitle: String {
        if activeSource == .phone {
            if !isPaused, let segment = watchSegment, let last = watchBuffer.last,
               segment.start.addingTimeInterval(last.timestampOffsetSeconds) >= segment.issued,
               abs(segment.start.addingTimeInterval(last.timestampOffsetSeconds).timeIntervalSinceNow) <= 12 {
                return "手机 + 手表辅助"
            }
            return sportRecording ? "iPhone · 运动模式" : "iPhone 记录"
        }
        guard let assist, assist.id == confirmedWatchID, assist.runningSince != nil else { return "Apple Watch 联动" }
        guard let last = assist.points.last,
              abs(assist.start.addingTimeInterval(last.timestampOffsetSeconds).timeIntervalSinceNow) <= 10 else {
            return "手表 · 手机定位中"
        }
        return "手表 + 手机辅助"
    }

    private var assist: WatchAssist?
    private var assistTimeout: Task<Void, Never>?
    private var assistExpiry: Task<Void, Never>?

    private func stopAssisting() {
        assistTimeout?.cancel()
        guard assist?.runningSince != nil, let start = assist?.start else { return }
        let pausedAt = max(0, Date.now.timeIntervalSince(start))
        assist?.runningSince = nil
        assist?.breaks.append(pausedAt)
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        locationManager.distanceFilter = 4
        // The final file may follow the live end message. Keep the buffer only in RAM.
        assistExpiry?.cancel()
        assistExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(900))
            guard !Task.isCancelled, self?.assist?.runningSince == nil else { return }
            self?.assist = nil
        }
    }

    private func updateAssist(_ payload: MirrorWalkLivePayload) {
        guard payload.sportRecording == true, AppSettingsStore.shared.sportRecording,
              let id = payload.walkID, id == confirmedWatchID,
              let start = payload.sportStartEpoch.map(Date.init(timeIntervalSince1970:)) ?? payload.startDate,
              let sent = payload.sportSignalEpoch.map(Date.init(timeIntervalSince1970:)) ?? payload.sentAt, abs(sent.timeIntervalSinceNow) < 12,
              locationManager.authorizationStatus == .authorizedAlways ||
              locationManager.authorizationStatus == .authorizedWhenInUse else {
            stopAssisting()
            return
        }
        if assist?.id != id {
            stopAssisting()
            assist = WatchAssist(id: id, start: start, lastSignal: sent)
        }
        guard let signal = assist?.lastSignal, sent >= signal else { return }
        assist?.lastSignal = sent
        if let family = payload.watchFamily.flatMap(WatchFamily.init(rawValue:)) {
            watchFamily = family
            assist?.family = family
        }
        if let breaks = payload.sportBreaks { assist?.watchBreaks = breaks }
        guard !isPaused else { stopAssisting(); return }
        if assist?.runningSince == nil {
            assistExpiry?.cancel()
            let now = Date()
            assist?.breaks.append(max(0, now.timeIntervalSince(start)))
            assist?.runningSince = now
            assist?.sampler = SportRoute()
            locationManager.distanceFilter = kCLDistanceFilterNone
            enablePhoneLocationUpdatesIfAuthorized()
        }
        assistTimeout?.cancel()
        assistTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.stopAssisting()
        }
    }

    private func appendAssist(_ locations: [CLLocation]) {
        guard let since = assist?.runningSince, let start = assist?.start,
              assist?.id == confirmedWatchID, let lastSignal = assist?.lastSignal else { return }
        guard abs(lastSignal.timeIntervalSinceNow) < 20 else { stopAssisting(); return }
        for loc in locations where loc.timestamp >= since && abs(loc.timestamp.timeIntervalSinceNow) <= 15 {
            let point = RoutePoint(timestampOffsetSeconds: loc.timestamp.timeIntervalSince(start),
                                   latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude,
                                   horizontalAccuracy: loc.horizontalAccuracy)
            let previous = assist?.points.last
            if assist?.sampler.accept(point, after: previous, resumedAt: since.timeIntervalSince(start),
                                      speed: loc.speed) != nil {
                assist?.points.append(point)
            }
        }
    }

    private func applyWatchLivePayload(_ payload: MirrorWalkLivePayload) async {
        guard payload.kind == .watchState else { return }
        // HealthKit can end before the watch's explicit save/discard signal.
        if payload.state == "ended", payload.discarded == true, let id = payload.walkID {
            CollarBLEManager.shared.markWatchDiscarded(walkID: id)
        }
        if payload.state == "ended", let id = payload.walkID {
            CollarBLEManager.shared.finishWatchWalk(id, device: payload.watchCollarDevice, discard: payload.discarded == true)
        }
        // 防止正在进行手机独立模式遛狗时被远端消息劫持
        if isRecording && activeSource == .phone { return }

        if let wid = payload.walkID {
            if wid == lastClosedWatchID { return }
            if payload.state != "ended", let sent = payload.sportSignalEpoch.map(Date.init(timeIntervalSince1970:)) ?? payload.sentAt,
               assist?.id == wid, let previous = assist?.lastSignal, sent < previous { return }
            if let confirmedWatchID, confirmedWatchID != wid {
                guard payload.state != "ended", let started = payload.startDate, started > (activeStartDate ?? .distantPast) else { return }
                endWatchCollar()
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
            stepCount = payload.stepCount
            estimatedDistance = payload.estimatedDistance == true
            if let remoteEvents = payload.events {
                // 按 event.id 合并保留两端打点，不丢失手机侧尚未传到手表的新点
                let remoteIDs = Set(remoteEvents.map(\.id))
                for command in PendingWalkCommand.dequeueAll(clear: false) where remoteIDs.contains(command.id) {
                    PendingWalkCommand.acknowledge(command.id)
                }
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
            // Neither a provisional HK mirror nor a delayed callback may start hardware.
            if WidgetWalkSnapshot.load().currentWalkID != activeWalkID { refreshWidgetSnapshot() }
            if let id = payload.walkID, let dog = payload.dogID, activeDogIDs == [dog],
               let sent = payload.sportSignalEpoch.map(Date.init(timeIntervalSince1970:)) ?? payload.sentAt,
               abs(sent.timeIntervalSinceNow) <= 12 {
                if let device = payload.watchCollarDevice {
                    // A provisioned watch is the sole starter. Do not race it with a delayed phone START.
                    CollarBLEManager.shared.rememberWatchWalk(id, device: device)
                } else {
                    engageCollarIfNeeded(walkID: id)
                }
            }
            updateAssist(payload)
            if currentActivity == nil {
                startLiveActivity()
            } else {
                updateLiveActivity(force: true)
            }
        } else if payload.state == "ended" {
            guard activeSource == .watch, isRecording else { return }
            endWatchCollar(discard: payload.discarded == true)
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

        guard let dogs = try? context.fetch(FetchDescriptor<DogEntity>()) else { return }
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
            "walkReceiptV1": true,
            "selectedDogID": AppSettingsStore.shared.selectedDogIDString,
            "hkWriteMode": AppSettingsStore.shared.hkWriteMode.rawValue,
            "sportRecording": AppSettingsStore.shared.sportRecording,
            "autoEndGuardEnabled": AppSettingsStore.shared.autoEndGuardEnabled,
            "puppyCapAlertEnabled": AppSettingsStore.shared.puppyCapAlertEnabled
        ]
        let settings = AppSettingsStore.shared
        ctx["collarDevice"] = ""
        if settings.collarAutoStartWalkEnabled, let device = settings.pairedCollarPeripheralID {
            let previous = WCSession.default.applicationContext
            let cached = (previous["collarDevice"] as? String) == device ? previous["collarGrant"] as? Data : nil
            if let grant = CollarBLEManager.shared.watchGrant ?? cached {
                ctx["collarDevice"] = device
                ctx["collarGrant"] = grant
                ctx["collarDog"] = settings.pairedCollarDogID?.uuidString
            }
        }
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
        if let activeLeaseContextData {
            ctx["activePhoneLease"] = activeLeaseContextData
        }

        do {
            try WCSession.default.updateApplicationContext(ctx)
        } catch {
            logger.error("updateApplicationContext failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    private func ingestWatchPackageData(_ data: Data, persistOnFailure: Bool, keepBoth: Bool = false) -> Bool {
        let context = ModelContext((modelContext ?? DogWalkModelContainer.shared.mainContext).container)
        context.autosaveEnabled = false
        do {
            var envelope = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
            var evidence = [UUID: (received: Int, used: Int)]()
            if let assist, let index = envelope.walks.firstIndex(where: {
                $0.source == .watch && $0.id == assist.id && abs($0.startDate.timeIntervalSince(assist.start)) < 1
            }) {
                let fusion = SportRoute.fusion(watch: envelope.walks[index].points,
                                              phone: assist.points, breaks: assist.breaks + assist.watchBreaks,
                                              family: assist.family)
                let points = fusion.points
                evidence[assist.id] = (assist.points.count, fusion.used)
                envelope.walks[index].points = points
                envelope.walks[index].bounds = GeoMath.bounds(for: points)
            }
            let defaultWalker = fetchDefaultWalker(context: context)
            let importedWalkIDs = try TransferImportExportService.commitImportReturningWalkIDs(
                envelope: envelope,
                overrideDogIDs: nil,
                overrideWalker: defaultWalker,
                forceImportTimeOverlaps: keepBoth,
                mergeWatchWithCollar: true,
                assistance: evidence,
                context: context
            )
            if let assist, envelope.walks.contains(where: { $0.source == .watch && $0.id == assist.id }) {
                stopAssisting()
                self.assist = nil
            }
            for walk in envelope.walks where walk.source == .watch {
                CollarBLEManager.shared.finishWatchWalk(walk.id, device: walk.watchCollarDevice)
                CollarBLEManager.shared.watchWalkImported(walk.id)
                acknowledgeWatchFile(walk.id)
            }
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
                        guard let entity = byID[wid], entity.placeName == nil, entity.placeEdited != true else { continue }
                        let (place, city) = await Self.walkPlace(entity.routePoints)
                        guard entity.modelContext != nil, entity.placeName == nil, entity.placeEdited != true else { continue }
                        entity.placeName = place
                        entity.cityName = entity.cityName ?? city
                        entity.updatedAt = .now
                        PersistenceHelper.save(context)
                        try? await Task.sleep(for: .milliseconds(350))
                    }
                    self.afterDataChanged(context: context)
                }
            }
            for walk in envelope.walks where walk.source == .watch && persistOnFailure {
                let file = watchRetryDirectory.appendingPathComponent(walk.id.uuidString + ".dogwalk")
                if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
            }
            processPendingWidgetCommands()
            lastWatchSyncMessage = importedWalkIDs.isEmpty ? "手表记录已去重同步" : "已从 Apple Watch 同步 \(importedWalkIDs.count) 条遛狗记录"
            afterDataChanged(context: context)
            return true
        } catch {
            if let issue = error as? TransferImportExportService.WatchImportIssue, issue == .overlapping,
               let packet = try? DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data),
               let walk = packet.walks.first {
                let file = watchRetryDirectory.appendingPathComponent(walk.id.uuidString + ".review")
                do {
                    try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    pendingWatchReviews[walk.id] = walk.startDate
                    acknowledgeWatchFile(walk.id)
                    lastWatchSyncMessage = "手表记录与已有散步时间重叠，已保留待核对。"
                    return true
                } catch {
                    lastWatchSyncMessage = "暂存失败，请检查储存空间。"
                    return false
                }
            }
            logger.error("Failed to ingest watch package: \(error.localizedDescription, privacy: .public)")
            if persistOnFailure {
                let retryID = (try? DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data))?.walks.first?.id ?? UUID()
                let fallbackURL = watchRetryDirectory.appendingPathComponent("\(retryID.uuidString).dogwalk")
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
            if status == .denied || status == .restricted { self.stopAssisting() }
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
            if self.isRecording, !self.isPaused, self.activeSource == .watch {
                self.appendAssist(locations)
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
                self.stopAssisting()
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
        let family = session.receivedApplicationContext["watchFamily"] as? String
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.watchFamily = installed ? (family.flatMap(WatchFamily.init(rawValue:)) ?? .unknown) : .unknown
            self.isWatchPaired = paired
            self.isWatchAppInstalled = installed
            self.isWatchReachable = reachable
            self.syncDogsCatalogToWatch()
            self.sendWatchLease(force: true)
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let family = session.receivedApplicationContext["watchFamily"] as? String
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.watchFamily = installed ? (family.flatMap(WatchFamily.init(rawValue:)) ?? .unknown) : .unknown
            self.isWatchPaired = paired
            self.isWatchAppInstalled = installed
            self.isWatchReachable = reachable
            if paired && installed {
                self.syncDogsCatalogToWatch()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let family = context["watchFamily"] as? String
        Task { @MainActor in
            self.watchFamily = family.flatMap(WatchFamily.init(rawValue:)) ?? .unknown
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
            if reachable {
                if self.watchLocked {
                    self.watchLocked = false
                    self.launchAttempts.resetCooldownForRecovery()
                }
                self.sendWatchLease(force: true)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let data = message["watchAction"] as? Data,
           let action = try? JSONDecoder().decode(WatchRemoteAction.self, from: data) {
            Task { @MainActor in await self.applyWatchAction(action) }
            return
        }
        if message["sportReady"] as? Bool == true {
            Task { @MainActor in self.sendWatchLease(force: true) }
            return
        }
        if let data = message["sportBatch"] as? Data, let batch = try? JSONDecoder().decode(SportFixBatch.self, from: data) {
            Task { @MainActor in self.receiveWatchBatch(batch) }
            return
        }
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
            if state.discarded == true { CollarBLEManager.shared.markWatchDiscarded(walkID: endedID) }
            guard self.confirmedWatchID == endedID else {
                CollarBLEManager.shared.finishWatchWalk(endedID, device: state.watchCollarDevice, discard: state.discarded == true)
                return
            }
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
