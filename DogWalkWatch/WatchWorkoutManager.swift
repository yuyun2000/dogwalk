import CoreLocation
import DogWalkCore
import Darwin
import Foundation
import HealthKit
import Observation
import OSLog
import WatchConnectivity
import WatchKit
import WidgetKit

struct WatchDogSummary: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let name: String
    let puppyCapMinutes: Int
    let dailyGoalMinutes: Int
}

struct WatchSocialQuickItem: Identifiable, Hashable, Codable, Sendable {
    let id: UUID?
    let title: String
}

private struct WatchActiveCheckpoint: Codable, Sendable {
    let walkID: UUID
    let startDate: Date
    let dogID: UUID
    let dogName: String
    let accumulatedSeconds: TimeInterval
    let distanceMeters: Double
    var stepCount: Int?
    var estimatedDistance: Bool?
    let events: [WalkEventDTO]
    let points: [RoutePoint]
    var savedAt: Date?
    var sportRecording: Bool?
    var sportBreaks: [Double]?
    var finished: WalkRecordDTO?
}

@MainActor
@Observable
final class WatchWorkoutManager: NSObject {
    static let shared = WatchWorkoutManager()
    let collar = WatchCollarController()

    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk.watchkitapp", category: "WatchWorkout")

    private static let unassigned = WatchDogSummary(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        name: "待认领 · 回手机选狗狗", puppyCapMinutes: 0, dailyGoalMinutes: 60)
    var dogs: [WatchDogSummary] = []
    var selectedDogID: UUID?

    // 由 iPhone / Agent 声明式布局与偏好驱动的手表配置（均持久化至本地缓存）
    var watchLayout: WatchLayoutSpec = WatchLayoutSpec()
    var workoutWriteMode: HealthKitWorkoutWriteMode = .otherProtectVO2
    var homeCoordinate: GeoCoordinate?
    private var sportBreaks: [Double] = []
    private var sportEnabled = false
    private(set) var sportRecording = false
    private var sportRoute = SportRoute()
    var autoEndGuardEnabled: Bool = true
    var puppyCapAlertEnabled: Bool = true
    var customSocialIDByTitle: [String: UUID] = [:]

    var isRecording = false
    var isPaused = false
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    var stepCount: Int?
    var estimatedDistance = false
    private let meter = WalkingMeter()
    private func beginMeter(at date: Date) {
        meter.reset(base: WalkingReading(distance: distanceMeters, steps: stepCount, estimated: estimatedDistance))
        meter.onChange = { [weak self] reading in
            self?.distanceMeters = reading.distance
            self?.stepCount = reading.steps
            self?.estimatedDistance = reading.estimated
        }
        if !isPaused { meter.resume(at: date) }
    }
    var heartRateBPM: Double = 0
    var events: [WalkEventDTO] = []
    var routePointCount: Int = 0
    var pendingTransferCount: Int = 0
    var isPhoneReachable = false
    var hasAlertedPuppyCap = false
    var autoEndSuggestion: AutoEndDetectionReason?
    var statusToast: String?

    private let healthStore = HKHealthStore()
    private let locationManager = CLLocationManager()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var routeBuilder: HKWorkoutRouteBuilder?
    private var routeInsertChain: Task<Void, Never>?

    private var isStarting = false
    private var isEnding = false
    private var activeDog: WatchDogSummary?
    private var resumeBoundary: Date?
    private var pauseControl = WatchPauseControl()
    private var recovering = false
    private var pendingFinish: WalkRecordDTO?
    var needsSaveRetry: Bool { pendingFinish != nil }
    var saving: Bool { isEnding }
    private var activeWalkID: UUID?
    private var startDate: Date?
    private var collectedPoints: [RoutePoint] = []
    private var latestLocation: CLLocation?
    private var timerTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var accumulatedSeconds: TimeInterval = 0
    private var resumeDate: Date?
    private var hasPromptedAutoEnd = false
    private var lastAutoEndCheckDate: Date?
    private var lastLivePushDate: Date?
    private var lastLivePushDistance: Double = 0

    var selectedDog: WatchDogSummary {
        if let activeDog { return activeDog }
        if let selectedDogID, let match = dogs.first(where: { $0.id == selectedDogID }) {
            return match
        }
        return dogs.first ?? Self.unassigned
    }

    func cycleSelectedDog() {
        guard !isRecording, dogs.count > 1 else { return }
        let idx = dogs.firstIndex(where: { $0.id == selectedDog.id }) ?? 0
        let next = dogs[(idx + 1) % dogs.count]
        selectedDogID = next.id
        saveCachedWatchConfig()
        updateComplicationSnapshot(isWalking: isRecording)
    }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .fitness
        locationManager.distanceFilter = 4
        loadCachedWatchConfig()
        activateConnectivity()
        if FileManager.default.fileExists(atPath: checkpointURL.path) {
            Task { await self.recoverActiveWorkoutSession() }
        } else {
            collar.recoverOrphan()
        }
        flushPendingTransfers()
        #if DEBUG
        applyStoreDemoStateIfRequested()
        #endif
    }

    #if DEBUG
    private func applyStoreDemoStateIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.first(where: { $0.hasPrefix("--store-demo-watch=") }) else { return }
        let mode = String(flag.dropFirst("--store-demo-watch=".count))
        let migaoID = UUID(uuidString: "11111111-2222-3333-4444-555555550001") ?? UUID()
        let doubaoID = UUID(uuidString: "11111111-2222-3333-4444-555555550002") ?? UUID()
        dogs = [
            WatchDogSummary(id: migaoID, name: "米糕", puppyCapMinutes: 0, dailyGoalMinutes: 60),
            WatchDogSummary(id: doubaoID, name: "豆包", puppyCapMinutes: 15, dailyGoalMinutes: 45)
        ]
        selectedDogID = migaoID
        isPhoneReachable = true
        if mode == "active" || mode == "controls" || mode == "status" {
            isRecording = true
            isPaused = false
            elapsedSeconds = 1122
            distanceMeters = 1385
            heartRateBPM = 106
            routePointCount = 42
            events = [
                WalkEventDTO(type: .pee, dogID: migaoID),
                WalkEventDTO(type: .pee, dogID: migaoID),
                WalkEventDTO(type: .poop, stoolScore: 4, dogID: migaoID),
                WalkEventDTO(type: .social, dogID: migaoID, reaction: .curious, note: "遇到拉布拉多")
            ]
        } else {
            isRecording = false
            isPaused = false
            elapsedSeconds = 0
            distanceMeters = 0
        }
    }
    #endif

    private static let family: WatchFamily = {
        #if targetEnvironment(simulator)
        return WatchFamily(machine: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "")
        #else
        var info = utsname()
        guard uname(&info) == 0 else { return .unknown }
        return withUnsafeBytes(of: &info.machine) { bytes in
            WatchFamily(machine: String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self))
        }
        #endif
    }()

    // Phone assistance has no local walk, saved workout or transfer file.
    private(set) var assistingPhone = false
    private(set) var awaitingPhoneLease = false
    private var lastLease: SportLease?
    private var remoteTimer: Task<Void, Never>?
    private var launchLeaseTimeout: Task<Void, Never>?
    private var alertedAssistWalkID: UUID?
    private var pendingAction: UUID?
    var showingWalk: Bool { isRecording || assistingPhone }
    var legacyAssistance: Bool { assistingPhone && lastLease?.phoneState == nil }
    var displayedWalkID: UUID? { assistingPhone ? lastLease?.id : activeWalkID }

    private func sendAction(_ command: MirrorWalkLivePayload.Command, event: WalkEventDTO? = nil) {
        guard let lease = lastLease, lease.phoneState != nil, WCSession.default.isReachable,
              abs(lease.issued.timeIntervalSinceNow) < 25 else {
            showToast("未连上手机，操作未发送")
            return
        }
        guard pendingAction == nil else { showToast("等待手机确认"); return }
        let action = WatchRemoteAction(walkID: lease.id, command: command,
            pauseRequested: command == .togglePause ? !isPaused : nil, event: event)
        guard let data = try? JSONEncoder().encode(action) else { return }
        pendingAction = action.id
        showToast("等待手机确认")
        WCSession.default.sendMessage(["watchAction": data], replyHandler: nil) { [weak self] _ in
            Task { @MainActor in self?.unconfirmed(action.id) }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            self?.unconfirmed(action.id)
        }
    }

    private func unconfirmed(_ id: UUID) {
        guard pendingAction == id else { return }
        pendingAction = nil
        showToast("未确认，请核对手机")
    }
    private var assistSince: Date?
    private var assistSampler = SportRoute()
    private var assistFixes: [RoutePoint] = []
    private var assistExpiry: Task<Void, Never>?
    private var launchConfig: HKWorkoutConfiguration?
    private var launchDate: Date?
    private var assistBuilder: HKLiveWorkoutBuilder?
    private var assistPulse: WatchPulse?
    private var assistEnergy: WatchEnergy?
    private var assistEnergyChunks: [WatchEnergy] = []
    private var lastAssistEnergyEnd: Date?
    private var lastAssistEnergyTotal: Double = 0
    private var lastProactiveBatchSent = Date.distantPast
    private var permissionRequestID: UUID?
    private var assistSession: HKWorkoutSession?
    private var declinedID: UUID?
    private static let assistMarker = "watch.sportAssistStarted"

    func handlePhoneLaunch(_ config: HKWorkoutConfiguration) {
        guard !isRecording, !isStarting, !isEnding, !recovering else { return }
        launchConfig = config
        launchDate = .now

        // Critical watchOS behavior: when woken in background by HKHealthStore.startWatchApp
        // (e.g. wrist-down / screen-off), we MUST start an HKWorkoutSession immediately so
        // watchOS keeps the app active instead of suspending it before WCSession becomes reachable.
        if !assistingPhone {
            awaitingPhoneLease = true
            startAssistWorkoutSessionIfNeeded(config: config)
            scheduleLaunchLeaseTimeout()
        } else if !isPaused {
            startAssistWorkoutSessionIfNeeded(config: config)
        }

        // Check if iPhone already published a fresh lease into applicationContext so we can
        // enter companion UI immediately even before WCSession.isReachable turns true.
        if WCSession.isSupported(), WCSession.default.activationState == .activated,
           let data = WCSession.default.receivedApplicationContext["activePhoneLease"] as? Data,
           let lease = try? JSONDecoder().decode(SportLease.self, from: data) {
            handleLease(lease, fromBackgroundContext: true)
        }
        requestLeaseIfLaunched()
    }

    func cancelAwaitingPhoneLease() {
        guard awaitingPhoneLease, !assistingPhone else { return }
        awaitingPhoneLease = false
        launchLeaseTimeout?.cancel()
        launchLeaseTimeout = nil
        launchConfig = nil
        launchDate = nil
        stopAssistSensors()
    }

    private func scheduleLaunchLeaseTimeout() {
        launchLeaseTimeout?.cancel()
        launchLeaseTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.awaitingPhoneLease, !self.assistingPhone else { return }
            self.cancelAwaitingPhoneLease()
        }
    }

    private func startAssistWorkoutSessionIfNeeded(config: HKWorkoutConfiguration) {
        guard assistSession == nil, workoutWriteMode != .localOnly,
              HKHealthStore.isHealthDataAvailable(),
              healthStore.authorizationStatus(for: .workoutType()) == .sharingAuthorized,
              let workout = try? HKWorkoutSession(healthStore: healthStore, configuration: config) else { return }
        let now = Date()
        let collector = workout.associatedWorkoutBuilder()
        let source = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
        source.enableCollection(for: HKQuantityType(.heartRate), predicate: nil)
        source.enableCollection(for: HKQuantityType(.activeEnergyBurned), predicate: nil)
        collector.dataSource = source
        collector.delegate = self
        assistBuilder = collector
        UserDefaults.standard.set(now, forKey: Self.assistMarker)
        assistSession = workout
        workout.delegate = self
        workout.startActivity(with: now)
        Task { [weak self] in
            guard self?.assistBuilder === collector else { return }
            do { try await collector.beginCollection(at: now) }
            catch {
                guard self?.assistBuilder === collector else { return }
                self?.stopAssistSensors()
                self?.showToast("未能采集健康数据，请检查手表授权")
            }
        }
    }

    func handleSceneBecameActive() {
        collar.retryIfNeeded()
        guard !isRecording, !isStarting, !isEnding, !recovering else { return }
        if !assistingPhone, WCSession.isSupported(), WCSession.default.activationState == .activated,
           let data = WCSession.default.receivedApplicationContext["activePhoneLease"] as? Data,
           let lease = try? JSONDecoder().decode(SportLease.self, from: data) {
            handleLease(lease, fromBackgroundContext: true)
        }
        requestLeaseIfLaunched()
    }

    private func requestLeaseIfLaunched() {
        guard !isRecording, WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["sportReady": true], replyHandler: nil, errorHandler: nil)
    }

    func declinePhoneAssistance() {
        declinedID = lastLease?.id
        cancelAwaitingPhoneLease()
        stopPhoneAssistance()
    }

    private func stopAssistSensors() {
        assistSince = nil
        assistFixes = []
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.distanceFilter = 4
        assistPulse = nil
        assistEnergy = nil
        assistEnergyChunks = []
        lastAssistEnergyEnd = nil
        lastAssistEnergyTotal = 0
        heartRateBPM = 0
        let oldBuilder = assistBuilder
        assistBuilder = nil
        oldBuilder?.delegate = nil
        oldBuilder?.discardWorkout()
        let oldSession = assistSession
        assistSession = nil
        oldSession?.delegate = nil
        oldSession?.end()
        UserDefaults.standard.removeObject(forKey: Self.assistMarker)
    }

    private func stopPhoneAssistance() {
        awaitingPhoneLease = false
        launchLeaseTimeout?.cancel()
        launchLeaseTimeout = nil
        guard assistingPhone else {
            stopAssistSensors()
            return
        }
        assistingPhone = false
        pendingAction = nil
        assistExpiry?.cancel()
        remoteTimer?.cancel()
        stopAssistSensors()
        activeDog = nil
        elapsedSeconds = 0
        distanceMeters = 0
        stepCount = nil
        estimatedDistance = false
        routePointCount = 0
        events = []
        isPaused = false
        sportRecording = false
        statusToast = nil
    }

    private func handleLease(_ lease: SportLease, fromBackgroundContext: Bool = false) {
        let maxAge: TimeInterval = fromBackgroundContext ? 35 : 10
        guard lease.supersedes(lastLease, maxAge: maxAge), !isRecording, !isStarting, !isEnding, !recovering,
              pendingFinish == nil, !FileManager.default.fileExists(atPath: checkpointURL.path) else { return }
        let legacy = MirrorWalkLivePayload(kind: .watchState, walkID: lease.id,
                                          state: lease.running ? "recording" : "ended")
        let state = lease.phoneState ?? legacy
        let isActiveState = state.walkID == lease.id && (state.state == "recording" || state.state == "paused")
        // Ignore an ended context lease if we aren't actively linked to that walk.
        if !isActiveState {
            if lastLease?.id == lease.id || awaitingPhoneLease {
                let wasActive = assistingPhone
                lastLease = lease
                stopPhoneAssistance()
                if wasActive && lease.phoneState?.state == "ended" { showToast("本次遛狗已结束") }
            }
            return
        }
        if lease.id == declinedID { return }
        if assistingPhone && lastLease?.id != lease.id { stopPhoneAssistance() }
        lastLease = lease
        awaitingPhoneLease = false
        launchLeaseTimeout?.cancel()
        launchLeaseTimeout = nil
        assistingPhone = true
        isPaused = state.state == "paused"
        let elapsedDrift = max(0, Int(-lease.issued.timeIntervalSinceNow))
        elapsedSeconds = (state.elapsedSeconds ?? 0) + (isPaused ? 0 : elapsedDrift)
        distanceMeters = state.distanceMeters ?? 0
        stepCount = state.stepCount
        estimatedDistance = state.estimatedDistance == true
        events = state.events ?? []
        sportRecording = state.sportRecording == true
        if let dog = state.dogID {
            activeDog = WatchDogSummary(id: dog, name: state.dogName ?? "狗狗",
                                        puppyCapMinutes: state.puppyCapMinutes ?? 0, dailyGoalMinutes: 60)
        }
        if alertedAssistWalkID != lease.id {
            alertedAssistWalkID = lease.id
            WKInterfaceDevice.current().play(.start)
        }
        if let ack = lease.acknowledgement, pendingAction == ack {
            pendingAction = nil
            showToast(lease.feedback ?? "手机已确认")
        }
        remoteTimer?.cancel()
        if !isPaused && !legacyAssistance {
            remoteTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self, self.assistingPhone else { return }
                    self.elapsedSeconds = (state.elapsedSeconds ?? 0) + max(0, Int(-lease.issued.timeIntervalSinceNow))
                }
            }
        }
        assistExpiry?.cancel()
        assistExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.stopPhoneAssistance()
            self?.showToast("联动中断，请核对手机")
        }
        guard !isPaused else {
            if assistSince != nil || assistSession != nil { stopAssistSensors() }
            return
        }
        // A reachable foreground Watch or background-woken Watch starts an unsaved
        // auxiliary HKWorkoutSession to stay active (and foreground on wrist raise).
        // Watch GPS is only enabled when sport mode requests companion GPS (lease.running).
        let config = HKWorkoutConfiguration()
        config.activityType = lease.heartMode == .outdoorWalking ? .walking : .other
        config.locationType = .outdoor
        let launched = launchDate.map { abs($0.timeIntervalSinceNow) < 25 } == true
        let requestedWorkout = lease.heartMode.map { $0 != .localOnly } ?? launched
        if requestedWorkout, workoutWriteMode != .localOnly, permissionRequestID != lease.id,
           healthStore.authorizationStatus(for: .workoutType()) == .notDetermined ||
            healthStore.authorizationStatus(for: HKQuantityType(.activeEnergyBurned)) == .notDetermined ||
            (lease.running && locationManager.authorizationStatus == .notDetermined) {
            permissionRequestID = lease.id
            Task { [weak self] in
                guard let self, self.assistingPhone, self.lastLease?.id == lease.id else { return }
                await self.requestPermissions()
                if self.assistingPhone, self.lastLease?.id == lease.id { self.requestLeaseIfLaunched() }
            }
        }
        if requestedWorkout {
            startAssistWorkoutSessionIfNeeded(config: launchConfig ?? config)
        } else if assistSession != nil {
            stopAssistSensors()
        }
        launchConfig = nil
        launchDate = nil
        if lease.running {
            if assistSince == nil, locationManager.authorizationStatus == .authorizedAlways ||
                locationManager.authorizationStatus == .authorizedWhenInUse {
                assistSince = .now
                assistSampler = SportRoute()
                locationManager.distanceFilter = kCLDistanceFilterNone
                locationManager.allowsBackgroundLocationUpdates = true
                locationManager.startUpdatingLocation()
            }
        } else if assistSince != nil {
            assistSince = nil
            assistFixes = []
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
            locationManager.distanceFilter = 4
        }
        let batch = makeAssistBatch(for: lease, includeHealth: requestedWorkout && lease.heartMode != nil && workoutWriteMode != .localOnly)
        if WCSession.default.isReachable, let data = try? JSONEncoder().encode(batch) {
            WCSession.default.sendMessage(["sportBatch": data], replyHandler: nil, errorHandler: nil)
            lastProactiveBatchSent = .now
        }
    }

    private func makeAssistBatch(for lease: SportLease, includeHealth: Bool) -> SportFixBatch {
        var batch = SportFixBatch(id: lease.id, family: Self.family, points: lease.running ? assistFixes : [])
        if includeHealth {
            batch.pulse = assistPulse
            batch.energy = assistEnergy
            var chunks = assistEnergyChunks
            if let current = assistEnergy {
                let tailStart = lastAssistEnergyEnd ?? current.start
                let tailDelta = current.kilocalories - lastAssistEnergyTotal
                if tailDelta > 0, current.through > tailStart {
                    chunks.append(WatchEnergy(start: tailStart, through: current.through, kilocalories: tailDelta))
                }
            }
            if !chunks.isEmpty {
                batch.energyChunks = chunks
            }
            if let avg = assistBuilder?.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?
                .doubleValue(for: HKUnit.count().unitDivided(by: .minute())), (20...300).contains(avg) {
                batch.sessionAverageHeartRate = avg
            }
            batch.needsWorkoutAuthorization = healthStore.authorizationStatus(for: .workoutType()) != .sharingAuthorized
        }
        return batch
    }

    private func pushProactiveAssistBatchIfNeeded() {
        guard assistingPhone, !isPaused, let lease = lastLease,
              WCSession.isSupported(), WCSession.default.isReachable,
              Date.now.timeIntervalSince(lastProactiveBatchSent) >= 5 else { return }
        let includeHealth = lease.heartMode != nil && lease.heartMode != .localOnly && workoutWriteMode != .localOnly
        let batch = makeAssistBatch(for: lease, includeHealth: includeHealth)
        if let data = try? JSONEncoder().encode(batch) {
            lastProactiveBatchSent = .now
            WCSession.default.sendMessage(["sportBatch": data], replyHandler: nil, errorHandler: nil)
        }
    }

    private func collectForPhone(_ locations: [CLLocation]) {
        guard !isPaused, assistSince != nil else { return }
        guard let lease = lastLease, let since = assistSince,
              abs(lease.issued.timeIntervalSinceNow) < 30 else {
            stopPhoneAssistance()
            return
        }
        for loc in locations where loc.timestamp >= since && abs(loc.timestamp.timeIntervalSinceNow) <= 15 {
            let fix = RoutePoint(timestampOffsetSeconds: loc.timestamp.timeIntervalSince(lease.start),
                                 latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude,
                                 horizontalAccuracy: loc.horizontalAccuracy)
            if assistSampler.accept(fix, after: assistFixes.last, speed: loc.speed) != nil {
                routePointCount += 1
                assistFixes.append(fix)
                if assistFixes.count > 24 { assistFixes.removeFirst() }
            }
        }
    }

    func requestPermissions() async {
        locationManager.requestWhenInUseAuthorization()
        guard workoutWriteMode != .localOnly, HKHealthStore.isHealthDataAvailable() else { return }
        let share: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.activeEnergyBurned)
        ]
        let read: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.activeEnergyBurned)
        ]
        do {
            try await healthStore.requestAuthorization(toShare: share, read: read)
        } catch {
            logger.error("Watch HealthKit authorization failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func startWalk() async {
        guard !assistingPhone, !isRecording, !isStarting, !isEnding, !recovering else { return }
        if FileManager.default.fileExists(atPath: checkpointURL.path) {
            await recoverActiveWorkoutSession()
            guard !isRecording, !FileManager.default.fileExists(atPath: checkpointURL.path) else {
                if !isRecording { showToast("上次散步尚未保存，请检查储存空间") }
                return
            }
        }
        isStarting = true
        defer { isStarting = false }

        await requestPermissions()

        let now = Date()
        let walkID = UUID()
        activeDog = selectedDog
        resumeBoundary = nil
        latestLocation = nil
        pauseControl = WatchPauseControl()
        sportBreaks = []
        sportRecording = sportEnabled
        sportRoute = SportRoute()
        locationManager.distanceFilter = sportRecording ? kCLDistanceFilterNone : 4
        activeWalkID = walkID
        startDate = now
        elapsedSeconds = 0
        distanceMeters = 0
        heartRateBPM = 0
        events = []
        collectedPoints = []
        routePointCount = 0
        hasAlertedPuppyCap = false
        hasPromptedAutoEnd = false
        autoEndSuggestion = nil
        accumulatedSeconds = 0
        resumeDate = now
        lastAutoEndCheckDate = now
        lastLivePushDate = now
        lastLivePushDistance = 0
        isRecording = true
        isPaused = false
        stepCount = nil
        estimatedDistance = false
        beginMeter(at: now)
        saveCheckpoint()
        collar.start(walkID, dog: selectedDog.id)

        if workoutWriteMode != .localOnly, HKHealthStore.isHealthDataAvailable() {
            let config = HKWorkoutConfiguration()
            config.activityType = (workoutWriteMode == .outdoorWalking) ? .walking : .other
            config.locationType = .outdoor
            var createdSession: HKWorkoutSession?
            do {
                let workoutSession = try HKWorkoutSession(healthStore: healthStore, configuration: config)
                createdSession = workoutSession
                let workoutBuilder = workoutSession.associatedWorkoutBuilder()
                let dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
                // `.other` 活动类型默认不采集步行距离，显式启用以确保 Apple 健身里同样记录距离
                dataSource.enableCollection(for: HKQuantityType(.distanceWalkingRunning), predicate: nil)
                workoutBuilder.dataSource = dataSource
                workoutSession.delegate = self
                workoutBuilder.delegate = self

                workoutSession.startActivity(with: now)
                try await workoutBuilder.beginCollection(at: now)

                self.session = workoutSession
                self.builder = workoutBuilder
                self.routeBuilder = HKWorkoutRouteBuilder(healthStore: healthStore, device: .local())

                do {
                    try await workoutSession.startMirroringToCompanionDevice()
                } catch {
                    logger.notice("startMirroringToCompanionDevice unavailable: \(error.localizedDescription, privacy: .public)")
                }
            } catch {
                createdSession?.end()
                self.session = nil
                self.builder = nil
                self.routeBuilder = nil
                logger.error("HKWorkoutSession start failed: \(error.localizedDescription, privacy: .public)")
                showToast("体能会话未就绪，已切换本机记录")
            }
        }

        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.startUpdatingLocation()
        startTicker()
        saveCheckpoint()
        WKInterfaceDevice.current().play(.start)
        updateComplicationSnapshot(isWalking: true)
        sendLiveStateToPhone(state: "recording")
    }

    func togglePause() {
        if assistingPhone { sendAction(.togglePause); return }
        guard isRecording, !isStarting, !isEnding, pendingFinish == nil else { return }
        if sportRecording, let startDate { sportBreaks.append(Date.now.timeIntervalSince(startDate)) }
        if isPaused {
            isPaused = false
            resumeDate = Date()
            resumeBoundary = resumeDate
            meter.resume(at: resumeDate ?? .now)
            session?.resume()
            locationManager.startUpdatingLocation()
            WKInterfaceDevice.current().play(.start)
            saveCheckpoint()
            sendLiveStateToPhone(state: "recording")
        } else {
            if let r = resumeDate {
                accumulatedSeconds += Date().timeIntervalSince(r)
            }
            meter.pause(at: .now)
            resumeDate = nil
            isPaused = true
            session?.pause()
            locationManager.stopUpdatingLocation()
            WKInterfaceDevice.current().play(.stop)
            saveCheckpoint()
            sendLiveStateToPhone(state: "paused")
        }
    }

    func logEvent(
        type: WalkEventType,
        stoolScore: Int? = nil,
        socialTitle: String? = nil,
        socialItemID: UUID? = nil,
        reaction: SocialReaction? = nil,
        note: String? = nil,
        existingID: UUID? = nil,
        eventTime: Date = .now
    ) {
        guard showingWalk, !isStarting, !isEnding, pendingFinish == nil else { return }
        if let existingID, events.contains(where: { $0.id == existingID }) {
            return
        }
        let loc: CLLocation? = {
            guard !assistingPhone, !isPaused, abs(eventTime.timeIntervalSinceNow) < 5,
                  [.authorizedWhenInUse, .authorizedAlways].contains(locationManager.authorizationStatus),
                  let fix = latestLocation ?? locationManager.location,
                  WalkEventLocation.usable(fix.timestamp, accuracy: fix.horizontalAccuracy, since: resumeDate) else { return nil }
            return fix
        }()
        let resolvedSocialID: UUID? = socialItemID ?? socialTitle.flatMap { title in
            customSocialIDByTitle[title] ?? SocializationCatalog.builtinItems.first { $0.title == title }?.id
        }
        let ev = WalkEventDTO(
            id: existingID ?? UUID(),
            walkID: displayedWalkID,
            type: type,
            timestamp: eventTime,
            latitude: loc?.coordinate.latitude,
            longitude: loc?.coordinate.longitude,
            stoolScore: stoolScore,
            dogID: selectedDog.id == Self.unassigned.id ? nil : selectedDog.id,
            socialItemID: resolvedSocialID,
            reaction: SocialReaction.recorded(for: type, choice: reaction),
            note: note ?? socialTitle
        )
        if assistingPhone { sendAction(.logEvent, event: ev.forCompanion); return }
        events.append(ev)
        saveCheckpoint()
        WKInterfaceDevice.current().play(.success)
        showToast("已记：\(note ?? socialTitle ?? type.displayName)")
        sendLiveStateToPhone(state: isPaused ? "paused" : "recording")
    }

    func endWalk(note: String? = nil) async {
        if assistingPhone { sendAction(.endWalk); return }
        guard isRecording, !isStarting, !isEnding, let walkID = activeWalkID, let startDate = startDate else { return }
        isEnding = true
        defer { isEnding = false }

        collar.end(walkID)
        if let pendingFinish {
            finishTransfer(pendingFinish)
            return
        }
        timerTask?.cancel()
        timerTask = nil
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false

        let endDate = Date()
        await meter.finish(at: endDate)
        // 等待已入队的 routeBuilder 串行插入完成，避免与 finishRoute 竞争
        await routeInsertChain?.value
        routeInsertChain = nil

        if !isPaused, let r = resumeDate {
            accumulatedSeconds += endDate.timeIntervalSince(r)
        }
        let finalSeconds = max(1, Int(accumulatedSeconds.rounded()))
        let thinned = sportRecording ? collectedPoints : GeoMath.thin(points: collectedPoints)
        let finalDistance = distanceMeters
        resumeDate = nil
        isPaused = true
        elapsedSeconds = finalSeconds
        saveCheckpoint()
        let eventsCopy = events
        let dog = selectedDog

        var hkID: UUID? = nil
        var avgHR: Double? = nil
        if let session, let builder {
            if let avgQty = builder.statistics(for: HKQuantityType(.heartRate))?.averageQuantity() {
                avgHR = avgQty.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            } else if heartRateBPM > 0 {
                avgHR = heartRateBPM
            }
            session.end()
            let metadata: [String: Any] = [
                DogWalkSchema.workoutWalkIDMetadataKey: walkID.uuidString,
                DogWalkSchema.workoutDogIDsMetadataKey: dog.id.uuidString,
                HKMetadataKeyIndoorWorkout: false
            ]
            do {
                try await builder.addMetadata(metadata)
                try await builder.endCollection(at: endDate)
                if let finishedWorkout = try await builder.finishWorkout() {
                    hkID = finishedWorkout.uuid
                    if let routeBuilder, !thinned.isEmpty {
                        _ = try await routeBuilder.finishRoute(with: finishedWorkout, metadata: metadata)
                    }
                }
            } catch {
                logger.error("Finish HealthKit workout failed: \(error.localizedDescription, privacy: .public)")
            }
        } else if heartRateBPM > 0 {
            avgHR = heartRateBPM
        }

        self.session = nil
        self.builder = nil
        self.routeBuilder = nil
        let dto = WalkRecordDTO(
            id: walkID,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: finalSeconds,
            distanceMeters: finalDistance,
            stepCount: stepCount, estimatedDistance: estimatedDistance,
            averageHeartRate: avgHR,
            source: .watch,
            walkerName: "我",
            hkWorkoutID: hkID,
            dogIDs: dog.id == Self.unassigned.id ? [] : [dog.id],
            note: note,
            events: eventsCopy,
            points: thinned,
            bounds: GeoMath.bounds(for: thinned)
        )
        finishTransfer(dto)
    }

    private func finishTransfer(_ dto: WalkRecordDTO) {
        guard enqueueTransferToPhone(envelope: DogWalkTransferEnvelope(walks: [dto]), walkID: dto.id) else {
            pendingFinish = dto
            saveCheckpoint()
            showToast("保存失败，请腾出空间后再点结束")
            return
        }
        pendingFinish = nil
        clearCheckpoint()
        sendLiveStateToPhone(state: "ended")
        updateComplicationSnapshot(isWalking: false, addedSeconds: dto.activeSeconds, lastEvents: dto.events)
        meter.reset()
        stepCount = nil
        estimatedDistance = false
        isRecording = false
        isPaused = false
        activeWalkID = nil
        activeDog = nil
        startDate = nil
        resumeDate = nil
        resumeBoundary = nil
        accumulatedSeconds = 0
        elapsedSeconds = 0
        distanceMeters = 0
        heartRateBPM = 0
        collectedPoints = []
        events = []
        routePointCount = 0
        pauseControl = WatchPauseControl()
        hasAlertedPuppyCap = false
        autoEndSuggestion = nil
        WKInterfaceDevice.current().play(.success)
        showToast("已保存并排队传回 iPhone")
    }

    func discardWalk() async {
        guard isRecording, !isStarting, !isEnding else { return }
        if let activeWalkID { collar.end(activeWalkID) }
        isEnding = true
        defer { isEnding = false }

        timerTask?.cancel()
        timerTask = nil
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        await routeInsertChain?.value
        routeInsertChain = nil

        if let session {
            session.end()
        }
        builder?.discardWorkout()
        routeBuilder?.discard()

        self.session = nil
        self.builder = nil
        self.routeBuilder = nil
        sendLiveStateToPhone(state: "ended", discarded: true)
        meter.reset()
        stepCount = nil
        estimatedDistance = false
        isRecording = false
        isPaused = false
        activeWalkID = nil
        activeDog = nil
        pendingFinish = nil
        startDate = nil
        collectedPoints = []
        events = []
        elapsedSeconds = 0
        distanceMeters = 0
        autoEndSuggestion = nil
        clearCheckpoint()
        updateComplicationSnapshot(isWalking: false)
        showToast("已放弃本次记录")
    }

    /// watchOS 崩溃恢复回调：恢复系统保留的活跃体能会话并接续计时/定位。
    func recoverActiveWorkoutSession() async {
        guard !assistingPhone, !recovering, !isRecording, !isStarting else { return }
        recovering = true
        defer { recovering = false }
        guard HKHealthStore.isHealthDataAvailable() else {
            recoverInterruptedCheckpointIfNeeded()
            return
        }
        do {
            guard let recovered = try await healthStore.recoverActiveWorkoutSession() else {
                recoverInterruptedCheckpointIfNeeded()
                return
            }
            // A crashed auxiliary session must never recover as a new independent walk.
            if let marker = UserDefaults.standard.object(forKey: Self.assistMarker) as? Date,
               let start = recovered.startDate, abs(start.timeIntervalSince(marker)) < 2 {
                recovered.associatedWorkoutBuilder().discardWorkout()
                recovered.end()
                UserDefaults.standard.removeObject(forKey: Self.assistMarker)
                return
            }
            let workoutBuilder = recovered.associatedWorkoutBuilder()
            recovered.delegate = self
            workoutBuilder.delegate = self
            self.session = recovered
            self.builder = workoutBuilder
            self.routeBuilder = HKWorkoutRouteBuilder(healthStore: healthStore, device: .local())
            // Reattach the draft to the system session before considering a standalone recovery.
            if let cp = readCheckpoint(), cp.finished == nil,
               abs((recovered.startDate ?? cp.startDate).timeIntervalSince(cp.startDate)) < 10 {
                sportRecording = cp.sportRecording ?? false
                sportBreaks = cp.sportBreaks ?? []
                activeWalkID = cp.walkID
                startDate = cp.startDate
                activeDog = dogs.first { $0.id == cp.dogID } ?? WatchDogSummary(
                    id: cp.dogID, name: cp.dogName, puppyCapMinutes: 0, dailyGoalMinutes: 60)
                events = cp.events
                collectedPoints = cp.points
                routePointCount = cp.points.count
                distanceMeters = cp.distanceMeters
                stepCount = cp.stepCount
                estimatedDistance = cp.estimatedDistance == true
                accumulatedSeconds = cp.accumulatedSeconds
                elapsedSeconds = Int(accumulatedSeconds.rounded())
            } else {
                recoverInterruptedCheckpointIfNeeded()
                activeWalkID = UUID()
                activeDog = selectedDog
                startDate = recovered.startDate ?? .now
                events = []
                collectedPoints = []
                routePointCount = 0
                distanceMeters = 0
                accumulatedSeconds = 0
                elapsedSeconds = 0
                heartRateBPM = 0
                pauseControl = WatchPauseControl()
                hasAlertedPuppyCap = false
            }
            sportRoute = SportRoute()
            locationManager.distanceFilter = sportRecording ? kCLDistanceFilterNone : 4
            resumeBoundary = .now
            self.isRecording = true
            self.isPaused = (recovered.state == .paused)
            if let activeWalkID { collar.start(activeWalkID, dog: selectedDog.id) }
            self.resumeDate = isPaused ? nil : Date()
            beginMeter(at: resumeBoundary ?? .now)
            locationManager.allowsBackgroundLocationUpdates = true
            if !isPaused { locationManager.startUpdatingLocation() }
            startTicker()
            sendLiveStateToPhone(state: isPaused ? "paused" : "recording")
            showToast("已恢复意外中断的遛狗会话")
        } catch {
            recoverInterruptedCheckpointIfNeeded()
            logger.error("recoverActiveWorkoutSession failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 崩溃断点与离线待传队列

    private var pendingDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("WatchPending", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var checkpointURL: URL {
        pendingDirectory.appendingPathComponent("active_checkpoint.json")
    }

    private func saveCheckpoint() {
        guard isRecording, let walkID = activeWalkID, let startDate else { return }
        let currentAcc = isPaused ? accumulatedSeconds : (accumulatedSeconds + (resumeDate.map { Date().timeIntervalSince($0) } ?? 0))
        let cp = WatchActiveCheckpoint(
            walkID: walkID,
            startDate: startDate,
            dogID: selectedDog.id,
            dogName: selectedDog.name,
            accumulatedSeconds: currentAcc,
            distanceMeters: distanceMeters,
            stepCount: stepCount, estimatedDistance: estimatedDistance,
            events: events,
            points: collectedPoints,
            savedAt: .now,
            sportRecording: sportRecording,
            sportBreaks: sportBreaks,
            finished: pendingFinish
        )
        do {
            let data = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(cp)
            try data.write(to: checkpointURL, options: .atomic)
        } catch {
            showToast("无法保存草稿，请检查储存空间")
        }
    }

    private func clearCheckpoint() {
        try? FileManager.default.removeItem(at: checkpointURL)
    }

    /// 若上次录制因崩溃中断且留下有效草稿（>30 秒或带事件），自动封装进待传队列防止数据丢失。
    private func readCheckpoint() -> WatchActiveCheckpoint? {
        WalkCheckpoint.load(WatchActiveCheckpoint.self, at: checkpointURL) {
            showToast("草稿损坏，已单独保留")
        }
    }

    private func recoverInterruptedCheckpointIfNeeded() {
        guard !isRecording, let cp = readCheckpoint() else { collar.recoverOrphan(); return }
        collar.end(cp.walkID)
        let queued = pendingDirectory.appendingPathComponent("\(cp.walkID.uuidString).dogwalk")
        if let bytes = try? Data(contentsOf: queued),
           let package = try? DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: bytes),
           package.walks.contains(where: { $0.id == cp.walkID }) {
            clearCheckpoint()
            return
        }
        guard cp.finished != nil || cp.accumulatedSeconds >= 30 || !cp.events.isEmpty || cp.points.count >= 2 else {
            clearCheckpoint()
            sendEndedAckToPhone(walkID: cp.walkID, discarded: true)
            return
        }
        let thinned = cp.sportRecording == true ? cp.points : GeoMath.thin(points: cp.points)
        let dto = cp.finished ?? WalkRecordDTO(
            id: cp.walkID,
            startDate: cp.startDate,
            endDate: cp.savedAt ?? cp.startDate.addingTimeInterval(max(1, cp.accumulatedSeconds)),
            activeSeconds: max(1, Int(cp.accumulatedSeconds.rounded())),
            distanceMeters: cp.distanceMeters,
            stepCount: cp.stepCount, estimatedDistance: cp.estimatedDistance,
            source: .watch,
            walkerName: "我",
            dogIDs: cp.dogID == Self.unassigned.id ? [] : [cp.dogID],
            note: "手表异常中断后自动恢复保存",
            events: cp.events,
            points: thinned,
            bounds: GeoMath.bounds(for: thinned)
        )
        guard enqueueTransferToPhone(envelope: DogWalkTransferEnvelope(walks: [dto]), walkID: cp.walkID) else {
            showToast("恢复失败，已保留草稿")
            return
        }
        clearCheckpoint()
        showToast("已恢复 1 条中断记录并排队传回")
    }

    private func enqueueTransferToPhone(envelope: DogWalkTransferEnvelope, walkID: UUID) -> Bool {
        let fileURL = pendingDirectory.appendingPathComponent("\(walkID.uuidString).dogwalk")
        do {
            var package = envelope
            for index in package.walks.indices {
                package.walks[index].watchCollarDevice = collar.device(for: walkID)
                package.walks[index].events = envelope.walks[index].events.map(\.forCompanion)
            }
            let data = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(package)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to write pending watch package: \(error.localizedDescription, privacy: .public)")
            return false
        }
        flushPendingTransfers()
        return true
    }

    private var waitingForReceipt: [String: Date] = [:]

    func flushPendingTransfers(force: Bool = false) {
        let files = (try? FileManager.default.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)) ?? []
        let packages = files.filter {
            $0.pathExtension == "dogwalk" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        pendingTransferCount = packages.count
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }

        // 按文件名去重在途传输，杜绝 N^2 重复入队与误删在途文件
        let inFlightNames = Set(WCSession.default.outstandingFileTransfers.map { $0.file.fileURL.lastPathComponent })
        for file in packages where !inFlightNames.contains(file.lastPathComponent) {
            let name = file.lastPathComponent
            if !force, let sent = waitingForReceipt[name], Date().timeIntervalSince(sent) < 300 { continue }
            let receipt = WCSession.default.receivedApplicationContext["walkReceiptV1"] as? Bool == true
            WCSession.default.transferFile(file, metadata: ["walkFile": name, "receipt": receipt])
            if receipt { waitingForReceipt[name] = .now }
        }
    }

    private func updateComplicationSnapshot(isWalking: Bool, addedSeconds: Int = 0, lastEvents: [WalkEventDTO] = []) {
        var snap = WidgetWalkSnapshot.load()
        snap.dogName = selectedDog.name
        snap.dailyGoalMinutes = max(1, selectedDog.dailyGoalMinutes)
        snap.singleWalkCapMinutes = selectedDog.puppyCapMinutes > 0 ? selectedDog.puppyCapMinutes : nil
        snap.isWalkingNow = isWalking
        snap.currentWalkStartDate = startDate
        snap.currentWalkDistanceMeters = distanceMeters
        if addedSeconds > 0 {
            if !ChineseFormat.calendar.isDateInToday(snap.updatedAt) {
                snap.todayWalkCount = 0
                snap.todayActiveSeconds = 0
            }
            snap.todayWalkCount += 1
            snap.todayActiveSeconds += addedSeconds
        }
        if let poop = lastEvents.last(where: { $0.type == .poop }) {
            snap.lastPoopDate = poop.timestamp
        }
        if let pee = lastEvents.last(where: { $0.type == .pee }) {
            snap.lastPeeDate = pee.timestamp
        }
        snap.updatedAt = .now
        snap.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func showToast(_ text: String) {
        statusToast = text
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    // MARK: - 本地持久化（离线启动不丢狗狗档案、家坐标与提醒偏好）

    private func saveCachedWatchConfig() {
        let defaults = UserDefaults(suiteName: DogWalkSchema.appGroupID) ?? .standard
        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: false)
        if let data = try? encoder.encode(watchLayout) {
            defaults.set(data, forKey: "watch.cachedLayout.v1")
        }
        if let dogsData = try? encoder.encode(dogs) {
            defaults.set(dogsData, forKey: "watch.cachedDogs.v1")
        }
        if let selectedDogID {
            defaults.set(selectedDogID.uuidString, forKey: "watch.cachedSelectedDogID.v1")
        } else {
            defaults.removeObject(forKey: "watch.cachedSelectedDogID.v1")
        }
        if let home = homeCoordinate, let homeData = try? encoder.encode(home) {
            defaults.set(homeData, forKey: "watch.cachedHome.v1")
        } else {
            defaults.removeObject(forKey: "watch.cachedHome.v1")
        }
        defaults.set(workoutWriteMode.rawValue, forKey: "watch.cachedHKMode.v1")
        defaults.set(sportEnabled, forKey: "watch.sportRecording.v1")
        defaults.set(autoEndGuardEnabled, forKey: "watch.cachedAutoEndGuard.v1")
        defaults.set(puppyCapAlertEnabled, forKey: "watch.cachedPuppyCapAlert.v1")
    }

    private func loadCachedWatchConfig() {
        let defaults = UserDefaults(suiteName: DogWalkSchema.appGroupID) ?? .standard
        let decoder = DogWalkJSON.makeDecoder()
        if let data = defaults.data(forKey: "watch.cachedLayout.v1"),
           let decoded = try? decoder.decode(WatchLayoutSpec.self, from: data) {
            watchLayout = decoded
        }
        if let dogsData = defaults.data(forKey: "watch.cachedDogs.v1"),
           let decodedDogs = try? decoder.decode([WatchDogSummary].self, from: dogsData),
           !decodedDogs.isEmpty {
            dogs = decodedDogs
        }
        if let idStr = defaults.string(forKey: "watch.cachedSelectedDogID.v1"),
           let uuid = UUID(uuidString: idStr) {
            selectedDogID = uuid
        }
        if let homeData = defaults.data(forKey: "watch.cachedHome.v1"),
           let decodedHome = try? decoder.decode(GeoCoordinate.self, from: homeData) {
            homeCoordinate = decodedHome
        }
        if let raw = defaults.string(forKey: "watch.cachedHKMode.v1"),
           let mode = HealthKitWorkoutWriteMode(rawValue: raw) {
            workoutWriteMode = mode
        }
        sportEnabled = defaults.bool(forKey: "watch.sportRecording.v1")
        if defaults.object(forKey: "watch.cachedAutoEndGuard.v1") != nil {
            autoEndGuardEnabled = defaults.bool(forKey: "watch.cachedAutoEndGuard.v1")
        }
        if defaults.object(forKey: "watch.cachedPuppyCapAlert.v1") != nil {
            puppyCapAlertEnabled = defaults.bool(forKey: "watch.cachedPuppyCapAlert.v1")
        }
    }

    private func startTicker() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecording, !self.isEnding else { break }
                if !self.isPaused, let r = self.resumeDate {
                    let now = Date()
                    self.elapsedSeconds = Int((self.accumulatedSeconds + now.timeIntervalSince(r)).rounded())
                    self.checkPuppyCap()
                    if self.lastAutoEndCheckDate == nil || now.timeIntervalSince(self.lastAutoEndCheckDate!) >= 60 {
                        self.lastAutoEndCheckDate = now
                        self.checkAutoEndGuard()
                    }
                    // The phone uses the sport heartbeat to expire companion GPS after disconnection.
                    let movedEnough = abs(self.distanceMeters - self.lastLivePushDistance) >= 30
                    let timeElapsed = self.lastLivePushDate == nil || now.timeIntervalSince(self.lastLivePushDate!) >= (self.sportRecording ? 5 : 20)
                    if movedEnough || timeElapsed {
                        self.saveCheckpoint()
                        self.lastLivePushDate = now
                        self.lastLivePushDistance = self.distanceMeters
                        self.sendLiveStateToPhone(state: "recording")
                    }
                }
            }
        }
    }

    private func checkPuppyCap() {
        guard puppyCapAlertEnabled, !hasAlertedPuppyCap, selectedDog.puppyCapMinutes > 0 else { return }
        if elapsedSeconds >= selectedDog.puppyCapMinutes * 60 {
            hasAlertedPuppyCap = true
            WKInterfaceDevice.current().play(.notification)
            showToast("已达幼犬上限 \(selectedDog.puppyCapMinutes) 分钟")
            sendLiveStateToPhone(state: isPaused ? "paused" : "recording")
        }
    }

    private func checkAutoEndGuard() {
        guard autoEndGuardEnabled, !hasPromptedAutoEnd, let startDate else { return }
        let wallClock = Date().timeIntervalSince(startDate)
        if let reason = AutoEndDetector.evaluate(
            points: collectedPoints,
            wallClockElapsedSeconds: wallClock,
            activeElapsedSeconds: elapsedSeconds,
            homeCenter: homeCoordinate
        ) {
            hasPromptedAutoEnd = true
            autoEndSuggestion = reason
            WKInterfaceDevice.current().play(.notification)
        }
    }

    private func activateConnectivity() {
        guard WCSession.isSupported() else { return }
        let wc = WCSession.default
        wc.delegate = self
        wc.activate()
    }

    private func sendLiveStateToPhone(state: String, discarded: Bool = false) {
        var payload = MirrorWalkLivePayload(
            kind: .watchState,
            walkID: activeWalkID,
            state: state,
            startDate: startDate,
            elapsedSeconds: elapsedSeconds,
            distanceMeters: distanceMeters,
            dogID: selectedDog.id,
            dogName: selectedDog.name,
            puppyCapMinutes: selectedDog.puppyCapMinutes,
            events: events.map(\.forCompanion)
        )
        payload.stepCount = stepCount
        payload.estimatedDistance = estimatedDistance
        payload.discarded = discarded
        payload.sportRecording = sportRecording
        payload.sentAt = .now
        payload.sportSignalEpoch = payload.sentAt?.timeIntervalSince1970
        payload.sportStartEpoch = startDate?.timeIntervalSince1970
        payload.sportBreaks = sportRecording ? sportBreaks : nil
        payload.watchFamily = Self.family.rawValue
        payload.watchCollarDevice = activeWalkID.flatMap { collar.device(for: $0) }
        guard let encoded = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(payload) else { return }

        // 1. 优先经 HKWorkoutSession 镜像通道直传（手机锁屏也能可靠送达）
        if let session {
            Task {
                try? await session.sendToRemoteWorkoutSession(data: encoded)
            }
        }
        // 2. 同时在 WCSession 可达时兜底同步（覆盖 .localOnly 无体能会话模式）
        if WCSession.isSupported(), WCSession.default.isReachable {
            WCSession.default.sendMessage(["mirrorPayload": encoded], replyHandler: nil, errorHandler: nil)
        }
        // 结束信号始终额外通过 transferUserInfo 可靠队列送达，避免 sendMessage 锁屏丢包导致 iPhone 端永久卡死镜像态。
        if state == "ended", let wid = activeWalkID {
            sendEndedAckToPhone(walkID: wid, discarded: discarded)
        }
    }

    private func sendEndedAckToPhone(walkID: UUID, discarded: Bool = false) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        var ended = MirrorWalkLivePayload(kind: .watchState, walkID: walkID, state: "ended")
        ended.discarded = discarded
        ended.watchCollarDevice = collar.device(for: walkID)
        if let ack = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(ended) {
            WCSession.default.transferUserInfo(["endedWalk": ack])
        }
    }

    private func applyRemoteCommand(_ payload: MirrorWalkLivePayload) async {
        guard payload.kind == .phoneCommand, let cmd = payload.command else { return }
        // 若手表已不在录制且手机仍在请求结束/放弃，立即回发 ended 确认解开手机端镜像等待。
        if !isRecording && !isStarting && !isEnding {
            if (cmd == .endWalk || cmd == .discardWalk), let wid = payload.walkID {
                sendEndedAckToPhone(walkID: wid)
            }
            return
        }
        guard isRecording, !isStarting, !isEnding,
              payload.walkID == nil || payload.walkID == activeWalkID else { return }
        switch cmd {
        case .togglePause:
            if pauseControl.shouldChange(payload, isPaused: isPaused) {
                togglePause()
            } else {
                sendLiveStateToPhone(state: isPaused ? "paused" : "recording")
            }
        case .endWalk:
            await endWalk(note: payload.finishNote)
        case .discardWalk:
            await discardWalk()
        case .logEvent:
            if let ev = payload.singleEvent {
                logEvent(
                    type: ev.type,
                    stoolScore: ev.stoolScore,
                    socialItemID: ev.socialItemID,
                    reaction: ev.reaction,
                    note: ev.note,
                    existingID: ev.id, eventTime: ev.timestamp
                )
            }
        }
    }

    private func applyApplicationContext(
        dogsJSON: Data?,
        selectedDogIDStr: String?,
        layoutData: Data?,
        hkModeRaw: String?,
        homeLat: Double?,
        homeLon: Double?,
        homeCleared: Bool?,
        sportRecording: Bool?,
        autoEndGuard: Bool?,
        puppyCapAlert: Bool?,
        customSocialJSON: Data?,
        phoneSnapshotData: Data?
    ) {
        let decoder = DogWalkJSON.makeDecoder()
        if let dogsJSON,
           let parsed = try? decoder.decode([WatchDogSummary].self, from: dogsJSON) {
            dogs = parsed
            if parsed.isEmpty { selectedDogID = nil }
        }
        if let selectedDogIDStr, let uuid = UUID(uuidString: selectedDogIDStr), dogs.contains(where: { $0.id == uuid }) {
            selectedDogID = uuid
        }
        if let layoutData,
           let decoded = try? decoder.decode(WatchLayoutSpec.self, from: layoutData) {
            watchLayout = decoded
        }
        if let hkModeRaw, let mode = HealthKitWorkoutWriteMode(rawValue: hkModeRaw) {
            workoutWriteMode = mode
        }
        if homeCleared == true {
            homeCoordinate = nil
        } else if let homeLat, let homeLon {
            homeCoordinate = GeoCoordinate(latitude: homeLat, longitude: homeLon)
        }
        if let sportRecording { sportEnabled = sportRecording }
        if let autoEndGuard {
            autoEndGuardEnabled = autoEndGuard
        }
        if let puppyCapAlert {
            puppyCapAlertEnabled = puppyCapAlert
        }
        if let customSocialJSON,
           let map = try? decoder.decode([String: UUID].self, from: customSocialJSON) {
            customSocialIDByTitle = map
        }
        if let phoneSnapshotData,
           let phoneSnap = try? decoder.decode(WidgetWalkSnapshot.self, from: phoneSnapshotData) {
            var merged = phoneSnap
            if isRecording {
                merged.isWalkingNow = true
                merged.currentWalkStartDate = startDate
                merged.currentWalkDistanceMeters = distanceMeters
            }
            merged.save()
            WidgetCenter.shared.reloadAllTimelines()
        } else {
            updateComplicationSnapshot(isWalking: isRecording)
        }
        saveCachedWatchConfig()
    }
}

extension WatchWorkoutManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !locations.isEmpty else { return }
        Task { @MainActor in
            if self.assistingPhone {
                self.collectForPhone(locations)
                return
            }
            guard let startDate = self.startDate, self.isRecording, !self.isPaused, !self.isEnding else { return }
            let now = Date()
            // 过滤精度差与过期缓存坐标，防止陈旧点破坏轨迹与路线
            let valid = locations.filter { loc in
                loc.horizontalAccuracy >= 0 &&
                loc.horizontalAccuracy <= 65 &&
                loc.timestamp >= (self.resumeBoundary ?? startDate.addingTimeInterval(-5)) &&
                abs(now.timeIntervalSince(loc.timestamp)) <= 15
            }
            guard !valid.isEmpty else { return }
            self.latestLocation = valid.last

            var acceptedLocations: [CLLocation] = []
            for loc in valid {
                let pt = RoutePoint(
                    timestampOffsetSeconds: max(0, loc.timestamp.timeIntervalSince(startDate)),
                    latitude: loc.coordinate.latitude,
                    longitude: loc.coordinate.longitude,
                    horizontalAccuracy: loc.horizontalAccuracy,
                    altitude: loc.verticalAccuracy >= 0 ? loc.altitude : nil
                )
                if self.sportRecording {
                    guard let meters = self.sportRoute.accept(pt, after: self.collectedPoints.last,
                        resumedAt: self.resumeBoundary?.timeIntervalSince(startDate), speed: loc.speed) else { continue }
                    self.meter.fix(at: max(startDate, loc.timestamp), meters: meters, accuracy: loc.horizontalAccuracy,
                                   coordinate: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude))
                    self.collectedPoints.append(pt)
                    acceptedLocations.append(loc)
                } else if let prev = self.collectedPoints.last {
                    switch GeoMath.evaluateLiveStep(from: prev, to: pt, resumedAtOffset: self.resumeBoundary?.timeIntervalSince(startDate)) {
                    case .acceptAndAddDistance(let seg):
                        self.meter.fix(at: max(startDate, loc.timestamp), meters: seg, accuracy: loc.horizontalAccuracy,
                                   coordinate: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude))
                        self.collectedPoints.append(pt)
                        acceptedLocations.append(loc)
                    case .acceptAsReanchor:
                        self.meter.fix(at: loc.timestamp, meters: 0, accuracy: loc.horizontalAccuracy,
                                   coordinate: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude))
                        self.collectedPoints.append(pt)
                        acceptedLocations.append(loc)
                    case .reject:
                        break
                    }
                } else {
                    self.meter.fix(at: max(startDate, loc.timestamp), meters: 0, accuracy: loc.horizontalAccuracy,
                                   coordinate: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude))
                    self.collectedPoints.append(pt)
                    acceptedLocations.append(loc)
                }
            }
            self.routePointCount = self.collectedPoints.count
            if !acceptedLocations.isEmpty && self.routePointCount % 10 == 0 {
                self.saveCheckpoint()
            }

            // 串行排入 HKWorkoutRouteBuilder，保证时间戳严格递增不乱序
            if let routeBuilder = self.routeBuilder, !acceptedLocations.isEmpty {
                let prevChain = self.routeInsertChain
                let batch = acceptedLocations
                self.routeInsertChain = Task {
                    await prevChain?.value
                    try? await routeBuilder.insertRouteData(batch)
                }
            }
        }
    }
}

extension WatchWorkoutManager: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            if self.assistSession === workoutSession {
                if toState == .ended || toState == .stopped || toState == .paused { self.declinePhoneAssistance() }
                return
            }
            guard self.session === workoutSession, workoutSession.state == toState else { return }
            if toState == .paused && !self.isPaused && self.isRecording {
                self.togglePause()
            } else if toState == .running && self.isPaused && self.isRecording {
                self.togglePause()
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            if self.assistSession === workoutSession { self.declinePhoneAssistance() }
            self.logger.error("HKWorkoutSession failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        let payloads = data
        Task { @MainActor in
            let decoder = DogWalkJSON.makeDecoder()
            for item in payloads {
                if let decoded = try? decoder.decode(MirrorWalkLivePayload.self, from: item) {
                    await self.applyRemoteCommand(decoded)
                }
            }
        }
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let energyType = HKQuantityType(.activeEnergyBurned)
        if collectedTypes.contains(energyType), let start = workoutBuilder.startDate,
           let stats = workoutBuilder.statistics(for: energyType),
           let kcal = stats.sumQuantity()?.doubleValue(for: .kilocalorie()), kcal > 0 {
            let through = min(stats.endDate, .now)
            let sample = WatchEnergy(start: start, through: through, kilocalories: kcal)
            Task { @MainActor in
                guard self.assistBuilder === workoutBuilder, (self.assistingPhone || self.awaitingPhoneLease), !self.isPaused else { return }
                self.assistEnergy = sample
                let chunkStart = self.lastAssistEnergyEnd ?? start
                let delta = kcal - self.lastAssistEnergyTotal
                if delta > 0, through > chunkStart,
                   (through.timeIntervalSince(chunkStart) >= 15 || delta >= 1.0) {
                    self.assistEnergyChunks.append(WatchEnergy(start: chunkStart, through: through, kilocalories: delta))
                    self.lastAssistEnergyEnd = through
                    self.lastAssistEnergyTotal = kcal
                }
                self.pushProactiveAssistBatchIfNeeded()
            }
        }
        let hrType = HKQuantityType(.heartRate)
        if collectedTypes.contains(hrType),
           let stats = workoutBuilder.statistics(for: hrType),
           let bpm = stats.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) {
            let date = stats.mostRecentQuantityDateInterval()?.start
            Task { @MainActor in
                if self.assistBuilder === workoutBuilder, (self.assistingPhone || self.awaitingPhoneLease), !self.isPaused, let date {
                    self.assistPulse = WatchPulse(time: date, bpm: bpm)
                    self.pushProactiveAssistBatchIfNeeded()
                } else if self.builder !== workoutBuilder { return }
                self.heartRateBPM = bpm
            }
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

extension WatchWorkoutManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        let ctx = session.receivedApplicationContext
        let hasContext = !ctx.isEmpty
        let dogsJSON = ctx["dogsJSON"] as? Data
        let selectedDogIDStr = ctx["selectedDogID"] as? String
        let layoutData = ctx["watchLayoutJSON"] as? Data
        let hkModeRaw = ctx["hkWriteMode"] as? String
        let homeLat = ctx["homeLat"] as? Double
        let homeLon = ctx["homeLon"] as? Double
        let homeCleared = ctx["homeCleared"] as? Bool
        let sport = ctx["sportRecording"] as? Bool
        let autoEndGuard = ctx["autoEndGuardEnabled"] as? Bool
        let puppyCapAlert = ctx["puppyCapAlertEnabled"] as? Bool
        let customSocialJSON = ctx["customSocialJSON"] as? Data
        let phoneSnap = ctx["phoneSnapshotJSON"] as? Data
        let remoteDevice = ctx["collarDevice"] as? String
        let remoteDog = ctx["collarDog"] as? String
        let remoteGrant = ctx["collarGrant"] as? Data
        let activePhoneLease = ctx["activePhoneLease"] as? Data

        Task { @MainActor in
            self.isPhoneReachable = reachable
            if activationState == .activated {
                try? WCSession.default.updateApplicationContext(["watchFamily": Self.family.rawValue])
                self.requestLeaseIfLaunched()
            }
            if hasContext {
                if remoteDevice != nil { self.collar.configure(device: remoteDevice, dog: remoteDog, grant: remoteGrant) }
                self.applyApplicationContext(
                    dogsJSON: dogsJSON,
                    selectedDogIDStr: selectedDogIDStr,
                    layoutData: layoutData,
                    hkModeRaw: hkModeRaw,
                    homeLat: homeLat,
                    homeLon: homeLon,
                    homeCleared: homeCleared,
                    sportRecording: sport,
                    autoEndGuard: autoEndGuard,
                    puppyCapAlert: puppyCapAlert,
                    customSocialJSON: customSocialJSON,
                    phoneSnapshotData: phoneSnap
                )
                if let activePhoneLease,
                   let lease = try? JSONDecoder().decode(SportLease.self, from: activePhoneLease) {
                    self.handleLease(lease, fromBackgroundContext: true)
                }
            }
            self.flushPendingTransfers()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isPhoneReachable = reachable
            if reachable {
                self.requestLeaseIfLaunched()
                self.flushPendingTransfers()
                if self.isRecording && !self.isEnding {
                    self.sendLiveStateToPhone(state: self.isPaused ? "paused" : "recording")
                }
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard error == nil else { return }
        // Older phones have no receipt protocol. New phones acknowledge only
        // after committing the walk or atomically saving a review copy.
        guard fileTransfer.file.metadata?["receipt"] as? Bool != true else { return }
        let name = fileTransfer.file.fileURL.lastPathComponent
        Task { @MainActor in self.completeFile(name) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let raw = userInfo["walkReceipt"] as? String, let id = UUID(uuidString: raw) else { return }
        Task { @MainActor in self.completeFile(id.uuidString + ".dogwalk") }
    }

    private func completeFile(_ name: String) {
        let file = pendingDirectory.appendingPathComponent(name)
        guard file.pathExtension == "dogwalk" else { return }
        waitingForReceipt.removeValue(forKey: name)
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) }
            catch { return }
        }
        flushPendingTransfers()
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let dogsJSON = applicationContext["dogsJSON"] as? Data
        let selectedDogIDStr = applicationContext["selectedDogID"] as? String
        let layoutData = applicationContext["watchLayoutJSON"] as? Data
        let hkModeRaw = applicationContext["hkWriteMode"] as? String
        let homeLat = applicationContext["homeLat"] as? Double
        let homeLon = applicationContext["homeLon"] as? Double
        let homeCleared = applicationContext["homeCleared"] as? Bool
        let sport = applicationContext["sportRecording"] as? Bool
        let autoEndGuard = applicationContext["autoEndGuardEnabled"] as? Bool
        let puppyCapAlert = applicationContext["puppyCapAlertEnabled"] as? Bool
        let customSocialJSON = applicationContext["customSocialJSON"] as? Data
        let phoneSnap = applicationContext["phoneSnapshotJSON"] as? Data
        let remoteDevice = applicationContext["collarDevice"] as? String
        let remoteDog = applicationContext["collarDog"] as? String
        let remoteGrant = applicationContext["collarGrant"] as? Data
        let activePhoneLease = applicationContext["activePhoneLease"] as? Data

        Task { @MainActor in
            if remoteDevice != nil { self.collar.configure(device: remoteDevice, dog: remoteDog, grant: remoteGrant) }
            self.applyApplicationContext(
                dogsJSON: dogsJSON,
                selectedDogIDStr: selectedDogIDStr,
                layoutData: layoutData,
                hkModeRaw: hkModeRaw,
                homeLat: homeLat,
                homeLon: homeLon,
                homeCleared: homeCleared,
                sportRecording: sport,
                autoEndGuard: autoEndGuard,
                puppyCapAlert: puppyCapAlert,
                customSocialJSON: customSocialJSON,
                phoneSnapshotData: phoneSnap
            )
            if let activePhoneLease,
               let lease = try? JSONDecoder().decode(SportLease.self, from: activePhoneLease) {
                self.handleLease(lease, fromBackgroundContext: true)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if let flushWalkID = message["sportFlush"] as? String {
            Task { @MainActor in
                guard let lease = self.lastLease, lease.id.uuidString == flushWalkID,
                      self.assistingPhone || self.awaitingPhoneLease else {
                    replyHandler([:])
                    return
                }
                let includeHealth = lease.heartMode != nil && lease.heartMode != .localOnly && self.workoutWriteMode != .localOnly
                let batch = self.makeAssistBatch(for: lease, includeHealth: includeHealth)
                if let data = try? JSONEncoder().encode(batch) {
                    replyHandler(["sportBatch": data])
                } else {
                    replyHandler([:])
                }
            }
            return
        }
        self.session(session, didReceiveMessage: message)
        replyHandler([:])
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let data = message["sportLease"] as? Data, let lease = try? JSONDecoder().decode(SportLease.self, from: data) {
            Task { @MainActor in self.handleLease(lease) }
            return
        }
        let mirrorData = message["mirrorPayload"] as? Data
        let cmd = message["command"] as? String
        let evTypeRaw = message["type"] as? String
        let stool = message["stoolScore"] as? Int
        let note = message["note"] as? String
        Task { @MainActor in
            if let mirrorData,
               let decoded = try? DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: mirrorData) {
                await self.applyRemoteCommand(decoded)
                return
            }
            switch cmd {
            case "togglePause":
                self.togglePause()
            case "endWalk":
                await self.endWalk(note: note)
            case "discardWalk":
                await self.discardWalk()
            case "logEvent":
                if let raw = evTypeRaw, let type = WalkEventType(rawValue: raw) {
                    self.logEvent(type: type, stoolScore: stool, note: note)
                }
            default:
                break
            }
        }
    }
}
