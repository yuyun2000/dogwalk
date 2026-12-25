import CoreLocation
import DogWalkCore
import Foundation
import HealthKit
import Observation
import SwiftData

@MainActor
@Observable
final class HealthKitManager {
    static let shared = HealthKitManager()

    private let store = HKHealthStore()

    var recentWalkingWorkouts: [HKWorkout] = []
    var isLoading = false
    var hasRequestedAuthorization = false
    var lastError: String?

    var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    private var readTypes: Set<HKObjectType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.heartRate)
        ]
    }

    private var shareTypes: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning)
        ]
    }

    enum WatchWakeOutcome: Equatable, Sendable {
        case launched
        case unavailable
        case locked
        case failed
    }

    func wakeWatch(mode: HealthKitWorkoutWriteMode) async -> WatchWakeOutcome {
        guard mode != .localOnly, isAvailable,
              store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else { return .unavailable }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = mode == .outdoorWalking ? .walking : .other
        configuration.locationType = .outdoor
        // A failed launch leaves the ongoing phone recording untouched.
        do {
            try await store.startWatchApp(toHandle: configuration)
            return .launched
        } catch {
            let nsError = error as NSError
            let desc = nsError.localizedDescription.lowercased()
            if nsError.domain == HKErrorDomain && nsError.code == HKError.Code.errorDatabaseInaccessible.rawValue
                || desc.contains("locked") || desc.contains("passcode") {
                return .locked
            }
            return .failed
        }
    }

    func wakeWatchForSport(mode: HealthKitWorkoutWriteMode) async -> Bool {
        await wakeWatch(mode: mode) == .launched
    }

    var needsEnergyUpgrade: Bool {
        isAvailable && store.authorizationStatus(for: .workoutType()) == .sharingAuthorized &&
        store.authorizationStatus(for: HKQuantityType(.activeEnergyBurned)) == .notDetermined
    }

    var needsEnergyAuthorization: Bool {
        isAvailable && store.authorizationStatus(for: HKQuantityType(.activeEnergyBurned)) != .sharingAuthorized
    }

    func requestAuthorization() async -> Bool {
        guard isAvailable else {
            lastError = "当前设备不支持 Apple 健康（HealthKit）。"
            return false
        }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            hasRequestedAuthorization = true
            lastError = nil
            return true
        } catch {
            lastError = "Apple 健康授权失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 注册 Apple Watch 体能训练镜像接收句柄，配合 Apple Watch 实机双端联动。
    func registerWorkoutMirroringHandler(onSessionReceived: @escaping @Sendable (HKWorkoutSession) -> Void) {
        guard isAvailable else { return }
        store.workoutSessionMirroringStartHandler = { session in
            onSessionReceived(session)
        }
    }

    /// 将 iPhone 独立模式录制的遛狗按用户选择的模式写入 Apple 健康（默认 `.other` 护 VO2 Max）。
    func saveWalkToHealthKit(
        walkID: UUID,
        dogIDs: [UUID],
        startDate: Date,
        endDate: Date,
        distanceMeters: Double,
        points: [RoutePoint],
        pauseIntervals: [DateInterval] = [],
        liveEnergy: [WatchEnergy] = [],
        energyCoverage: (Bool) -> Void = { _ in },
        writeMode: HealthKitWorkoutWriteMode = .otherProtectVO2
    ) async -> UUID? {
        guard isAvailable, writeMode != .localOnly else { return nil }
        let config = HKWorkoutConfiguration()
        config.activityType = (writeMode == .outdoorWalking) ? .walking : .other
        config.locationType = .outdoor

        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: startDate)
            if distanceMeters > 0 {
                let sample = HKQuantitySample(
                    type: HKQuantityType(.distanceWalkingRunning),
                    quantity: HKQuantity(unit: .meter(), doubleValue: distanceMeters),
                    start: startDate,
                    end: endDate
                )
                try await builder.addSamples([sample])
            }

            let complete = await addActiveEnergy(to: builder, window: .init(start: startDate, end: endDate, pauses: pauseIntervals),
                                  live: liveEnergy)
            energyCoverage(complete)
            if !pauseIntervals.isEmpty {
                var hkEvents: [HKWorkoutEvent] = []
                for interval in pauseIntervals {
                    let clampedStart = max(startDate, min(endDate, interval.start))
                    let clampedEnd = max(clampedStart, min(endDate, interval.end))
                    if clampedEnd > clampedStart {
                        hkEvents.append(HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: clampedStart, duration: 0), metadata: nil))
                        hkEvents.append(HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: clampedEnd, duration: 0), metadata: nil))
                    }
                }
                if !hkEvents.isEmpty {
                    try await builder.addWorkoutEvents(hkEvents)
                }
            }

            let metadata: [String: Any] = [
                DogWalkSchema.workoutWalkIDMetadataKey: walkID.uuidString,
                DogWalkSchema.workoutDogIDsMetadataKey: dogIDs.map(\.uuidString).joined(separator: ","),
                HKMetadataKeyIndoorWorkout: false
            ]
            try await builder.addMetadata(metadata)
            try await builder.endCollection(at: endDate)
            guard let workout = try await builder.finishWorkout() else { return nil }

            if points.count > 1 {
                let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
                let clLocations: [CLLocation] = points.compactMap { p in
                    guard GeoCoordinate(latitude: p.latitude, longitude: p.longitude).isValid else { return nil }
                    let rawDate = startDate.addingTimeInterval(p.timestampOffsetSeconds)
                    let clampedDate = max(startDate, min(endDate, rawDate))
                    let hasAlt = p.altitude?.isFinite == true
                    return CLLocation(
                        coordinate: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                        altitude: hasAlt ? (p.altitude ?? 0) : 0,
                        horizontalAccuracy: max(1, p.horizontalAccuracy),
                        verticalAccuracy: hasAlt ? 10 : -1,
                        timestamp: clampedDate
                    )
                }
                if !clLocations.isEmpty {
                    do {
                        try await routeBuilder.insertRouteData(clLocations)
                        _ = try await routeBuilder.finishRoute(with: workout, metadata: metadata)
                    } catch {
                        lastError = "训练已保存，路线写入失败。"
                    }
                }
            }
            return workout.uuid
        } catch {
            lastError = "写入 Apple 健康失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func activeIntervals(in window: WalkHealthWindow) -> [DateInterval] {
        guard window.start < window.end else { return [] }
        let sortedPauses = window.pauses
            .filter { $0.duration > 0 && $0.end > window.start && $0.start < window.end }
            .sorted { $0.start < $1.start }
        var intervals: [DateInterval] = []
        var cursor = window.start
        for pause in sortedPauses {
            let pStart = max(window.start, pause.start)
            let pEnd = min(window.end, pause.end)
            if pStart > cursor {
                intervals.append(DateInterval(start: cursor, end: pStart))
            }
            cursor = max(cursor, pEnd)
        }
        if cursor < window.end {
            intervals.append(DateInterval(start: cursor, end: window.end))
        }
        return intervals
    }

    private func activeIntervalsPredicate(for window: WalkHealthWindow) -> NSPredicate? {
        let intervals = activeIntervals(in: window)
        guard !intervals.isEmpty else { return nil }
        let preds = intervals.map {
            HKQuery.predicateForSamples(withStart: $0.start, end: $0.end, options: [])
        }
        return preds.count == 1 ? preds[0] : NSCompoundPredicate(orPredicateWithSubpredicates: preds)
    }

    /// HealthKit native discrete average heart rate over active (non-paused) intervals,
    /// matching Apple Fitness's calculation.
    private func statisticsAverageHeartRate(in window: WalkHealthWindow) async throws -> Double? {
        guard let pred = activeIntervalsPredicate(for: window) else { return nil }
        let type = HKQuantityType(.heartRate)
        let desc = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: pred),
            options: .discreteAverage
        )
        let stats = try await desc.result(for: store)
        guard let bpm = stats?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
              (20...300).contains(bpm) else { return nil }
        return bpm
    }

    /// HealthKit native deduplicated cumulative sum (respecting Watch source priority and
    /// exact boundary clipping) over active non-paused intervals.
    private func statisticsWatchSum(_ type: HKQuantityType, unit: HKUnit, in window: WalkHealthWindow) async throws -> Double? {
        let rows = try await watchSamples(type, in: window, includeBoundaryOverlap: true)
        guard !rows.isEmpty, let timePred = activeIntervalsPredicate(for: window) else { return nil }
        let watchSources = Set(rows.map(\.sourceRevision.source))
        let sourcePred = HKQuery.predicateForObjects(from: watchSources)
        let combined = NSCompoundPredicate(andPredicateWithSubpredicates: [timePred, sourcePred])
        let desc = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: combined),
            options: .cumulativeSum
        )
        let stats = try await desc.result(for: store)
        guard let total = stats?.sumQuantity()?.doubleValue(for: unit), total.isFinite, total > 0 else { return nil }
        return total
    }

    // Only sensor samples from the requested window. HealthKit may withhold
    // sourceRevision.productType even when the sample's device is a Watch.
    private func watchSamples(_ type: HKQuantityType, in window: WalkHealthWindow,
                              includeBoundaryOverlap: Bool = false) async throws -> [HKQuantitySample] {
        let predicate = HKQuery.predicateForSamples(
            withStart: window.start,
            end: window.end,
            options: includeBoundaryOverlap ? [] : [.strictStartDate, .strictEndDate]
        )
        let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: predicate)],
                                            sortDescriptors: [])
        return try await query.result(for: store).sorted { $0.startDate < $1.startDate }.filter { row in
            let manual = row.metadata?[HKMetadataKeyWasUserEntered] as? Bool == true
            guard !manual, WalkHealthWindow.isWatch(product: row.sourceRevision.productType, model: row.device?.model) else {
                return false
            }
            if includeBoundaryOverlap {
                let clampedStart = max(window.start, row.startDate)
                let clampedEnd = min(window.end, row.endDate)
                return clampedEnd > clampedStart && window.includes(clampedStart, clampedEnd, manual: false)
            }
            return window.includes(row.startDate, row.endDate, manual: false)
        }
    }

    private func cumulativeSamples(_ type: HKQuantityType, unit: HKUnit, in window: WalkHealthWindow) async throws -> [HKQuantitySample] {
        let rows = try await watchSamples(type, in: window)
        var selected = [HKQuantitySample]()
        for row in rows {
            let value = row.quantity.doubleValue(for: unit)
            guard value.isFinite, value > 0, row.endDate > row.startDate,
                  row.startDate >= (selected.last?.endDate ?? window.start) else { continue }
            selected.append(row)
        }
        return selected
    }

    private func clampLiveEnergyToWindow(_ live: [WatchEnergy], window: WalkHealthWindow) -> [WatchEnergy] {
        live.compactMap { seg in
            // Tolerate up to 2s Watch↔iPhone clock skew at outer walk boundaries without crossing pauses.
            let startDiff = window.start.timeIntervalSince(seg.start)
            let endDiff = seg.through.timeIntervalSince(window.end)
            guard startDiff <= 2, endDiff <= 2 else { return nil }
            let clampedStart = max(window.start, seg.start)
            let clampedEnd = min(window.end, seg.through)
            guard clampedEnd > clampedStart, window.includes(clampedStart, clampedEnd) else { return nil }
            return WatchEnergy(start: clampedStart, through: clampedEnd, kilocalories: seg.kilocalories)
        }
    }

    private func addActiveEnergy(to builder: HKWorkoutBuilder, window: WalkHealthWindow,
                                 live: [WatchEnergy]) async -> Bool {
        let type = HKQuantityType(.activeEnergyBurned)
        guard store.authorizationStatus(for: type) == .sharingAuthorized else { return false }
        do {
            // If Watch was unreachable during the walk, allow brief time for HealthKit sync.
            if live.isEmpty {
                try? await Task.sleep(for: .milliseconds(1500))
            }
            // Attach existing samples by identity. Never rewrite the same period
            // as a second set of calories. The helper builder itself is discarded.
            var samples = try await cumulativeSamples(HKQuantityType(.activeEnergyBurned), unit: .kilocalorie(), in: window)
            let normalizedLive = clampLiveEnergyToWindow(live, window: window)
            let coverage = WalkEnergy.uncovered(normalizedLive, existing: samples.map {
                DateInterval(start: $0.startDate, end: $0.endDate)
            }, window: window)
            for segment in coverage.additions {
                samples.append(HKQuantitySample(type: type,
                    quantity: HKQuantity(unit: .kilocalorie(), doubleValue: segment.kilocalories),
                    start: segment.start, end: segment.through))
            }
            if !samples.isEmpty {
                try await builder.addSamples(samples.sorted { $0.startDate < $1.startDate })
            }
            return !coverage.partial && !samples.isEmpty
        } catch {
            lastError = "动态能量未能关联，继续保存训练与路线。"
            return false
        }
    }

    struct LocalReadout {
        var status: String
        var kilocalories: Double?
        var workoutKilocalories: Double?
        var workoutEnergy = false
        var watchDistance: Double?
    }

    // Only the phone that recorded this walk may search the surrounding time
    // window. A restored link by itself needs an exact local workout match.
    func recoverWatchPulse(for walk: WalkEntity, in context: ModelContext) async -> LocalReadout {
        let id = walk.id, start = walk.startDate, end = walk.endDate
        let source = walk.source
        guard (source == .phone || source == .watch), isAvailable, !DogWalkModelContainer.isStoreDemoMode,
              AppSettingsStore.shared.hkWriteMode != .localOnly,
              let link = LocalHealthBoundary.link(for: id, in: context),
              link.hkWorkoutID != nil || (source == .phone && link.allowsTimeLookup),
              start < end, end.timeIntervalSince(start) <= 24*3600 else { return .init(status: "unavailable") }
        let pauses = link.pulsePauses.flatMap { try? JSONDecoder().decode([DateInterval].self, from: $0) }
        let window = WalkHealthWindow(start: start, end: end, pauses: pauses ?? [])
        let canSearch = source == .phone && link.allowsTimeLookup
        let canMatchTime = canSearch && (pauses != nil || end.timeIntervalSince(start) - Double(walk.activeSeconds) <= 2)
        // Older releases sometimes saved the workout and then lost its UUID
        // on route failure. Match by our walk metadata, never by time alone.
        let originalWorkoutID = link.hkWorkoutID
        let predicate: NSPredicate
        if let uuid = originalWorkoutID {
            predicate = HKQuery.predicateForObject(with: uuid)
        } else {
            predicate = HKQuery.predicateForObjects(withMetadataKey: DogWalkSchema.workoutWalkIDMetadataKey,
                                                     allowedValues: [id.uuidString])
        }
        let matches = (try? await fetchWorkouts(predicate: predicate))?.filter { found in
            (found.uuid == originalWorkoutID || found.metadata?[DogWalkSchema.workoutWalkIDMetadataKey] as? String == id.uuidString) &&
                abs(found.startDate.timeIntervalSince(start)) < 2 && abs(found.endDate.timeIntervalSince(end)) < 2
        }
        let workout = matches?.count == 1 ? matches?.first : nil
        guard workout != nil || canSearch else { return .init(status: "unavailable") }
        var result = LocalReadout(status: "empty")
        var average = workout.flatMap(averageHeartRate(for:)).flatMap { (20...300).contains($0) ? $0 : nil }
        let fromWorkout = average != nil
        var count: Int?
        if average == nil {
            if canMatchTime {
                do {
                    let hrSamples = try await watchSamples(HKQuantityType(.heartRate), in: window, includeBoundaryOverlap: true)
                    if !hrSamples.isEmpty {
                        count = Set(hrSamples.map(\.startDate)).count
                        if let statsAvg = try await statisticsAverageHeartRate(in: window) {
                            average = statsAvg
                        } else {
                            var values = [Date: Double]()
                            for sample in hrSamples {
                                let bpm = sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                                if (20...300).contains(bpm) { values[sample.startDate] = bpm }
                            }
                            if !values.isEmpty {
                                count = values.count
                                average = values.values.reduce(0, +) / Double(values.count)
                            }
                        }
                    }
                } catch { result.status = "queryFailed" }
            } else if canSearch { result.status = "pauses" }
        }
        let workoutKcal: Double? = {
            guard let kcal = workout?.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?
                .doubleValue(for: .kilocalorie()), kcal.isFinite, kcal > 0 else { return nil }
            return kcal
        }()
        result.workoutKilocalories = workoutKcal
        let windowKcal: Double? = canMatchTime
            ? (try? await statisticsWatchSum(HKQuantityType(.activeEnergyBurned), unit: .kilocalorie(), in: window))
            : nil
        if let workoutKcal {
            // If an older workout only captured a small fraction of Watch active energy
            // (e.g. Watch synced late after walk end), show the full Watch energy while
            // letting the UI explain what the saved Fitness workout recorded.
            if let windowKcal, windowKcal > workoutKcal * 1.35 + 5 {
                result.kilocalories = windowKcal
                result.workoutEnergy = false
            } else {
                result.kilocalories = workoutKcal
                result.workoutEnergy = true
            }
        } else if let windowKcal {
            result.kilocalories = windowKcal
            result.workoutEnergy = false
        }

        if canMatchTime, let watchDist = try? await statisticsWatchSum(
            HKQuantityType(.distanceWalkingRunning), unit: .meter(), in: window
        ) {
            result.watchDistance = watchDist
        }

        guard !Task.isCancelled, walk.modelContext != nil, link.modelContext != nil,
              link.hkWorkoutID == originalWorkoutID,
              !walk.isDeleted, !link.isDeleted, walk.source == source,
              walk.id == id, walk.startDate == start, walk.endDate == end, link.walkID == id,
              AppSettingsStore.shared.hkWriteMode != .localOnly else { return .init(status: "changed") }
        // Upgrade from a sparse live WC stream (or earlier partial sync) once HealthKit
        // has the authoritative workout/Watch heart-rate statistics.
        let healthBetterThanLive = link.pulseFromWorkout != true && (
            fromWorkout ||
            (link.healthSampleCount == nil && (count ?? 0) > 0) ||
            (count ?? 0) > (link.healthSampleCount ?? 0)
        )
        let upgrade = link.averageHeartRate == nil || healthBetterThanLive
        let repairID = originalWorkoutID == nil && workout != nil
        if link.averageHeartRate != nil { result.status = "existing" }
        guard repairID || (upgrade && average != nil) else { return result }
        let previous = (link.averageHeartRate, link.healthSampleCount, link.pulseFromWorkout, link.updatedAt)
        if repairID { link.hkWorkoutID = workout?.uuid }
        if upgrade, let average {
            link.averageHeartRate = average
            link.healthSampleCount = count
            link.pulseFromWorkout = fromWorkout
            result.status = "recovered"
        }
        link.updatedAt = .now
        guard PersistenceHelper.save(context) else {
            link.hkWorkoutID = originalWorkoutID
            (link.averageHeartRate, link.healthSampleCount, link.pulseFromWorkout, link.updatedAt) = previous
            return .init(status: "saveFailed")
        }
        return result
    }

    /// 读取最近 N 天的 Apple 健康户外步行及本应用以 `.other`（护 VO2 Max）写入的训练，用于历史回补与丢包兜底。
    func loadRecentWalkingWorkouts(days: Int = 30) async {
        guard isAvailable else { return }
        isLoading = true
        defer { isLoading = false }

        let start = ChineseFormat.calendar.date(byAdding: .day, value: -days, to: .now) ?? .distantPast
        let datePredicate = HKQuery.predicateForSamples(withStart: start, end: nil, options: .strictStartDate)
        let typePredicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
            HKQuery.predicateForWorkouts(with: .walking),
            HKQuery.predicateForWorkouts(with: .other)
        ])
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [typePredicate, datePredicate])

        do {
            let all = try await fetchWorkouts(predicate: predicate)
            // `.walking` 全部保留；`.other` 仅保留带有本 App 标识或户外标记的记录，避免混入室内力量训练
            recentWalkingWorkouts = all.filter { w in
                if w.workoutActivityType == .walking { return true }
                if w.metadata?[DogWalkSchema.workoutWalkIDMetadataKey] != nil { return true }
                if w.sourceRevision.source.bundleIdentifier.hasPrefix("com.yunxuanwu.dogwalk") { return true }
                if let indoor = w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool, indoor == false { return true }
                return false
            }
            lastError = nil
        } catch {
            lastError = "读取 Apple 健康记录失败：\(error.localizedDescription)"
        }
    }

    func convertToWalkDTO(_ workout: HKWorkout, dogIDs: [UUID], walkerID: UUID?, walkerName: String) async -> WalkRecordDTO {
        let coords = (try? await routePoints(for: workout)) ?? []
        let dist = distanceMeters(for: workout) ?? GeoMath.totalDistanceMeters(points: coords)
        let hr = averageHeartRate(for: workout)
        let explicitWalkID = (workout.metadata?[DogWalkSchema.workoutWalkIDMetadataKey] as? String).flatMap(UUID.init(uuidString:))

        return WalkRecordDTO(
            id: explicitWalkID ?? UUID(),
            startDate: workout.startDate,
            endDate: workout.endDate,
            activeSeconds: max(1, Int(workout.duration.rounded())),
            distanceMeters: dist,
            averageHeartRate: hr,
            source: .healthKit,
            walkerID: walkerID,
            walkerName: walkerName,
            hkWorkoutID: workout.uuid,
            dogIDs: dogIDs,
            placeName: nil,
            cityName: nil,
            note: "从 Apple 健康（\(workout.sourceRevision.source.name)）导入",
            events: [],
            points: coords,
            bounds: GeoMath.bounds(for: coords)
        )
    }

    func distanceMeters(for workout: HKWorkout) -> Double? {
        workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
            .sumQuantity()?
            .doubleValue(for: .meter())
    }

    func averageHeartRate(for workout: HKWorkout) -> Double? {
        workout.statistics(for: HKQuantityType(.heartRate))?
            .averageQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
    }

    private func fetchWorkouts(predicate: NSPredicate) async throws -> [HKWorkout] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: []
        )
        let results = try await descriptor.result(for: store)
        return results.sorted { $0.startDate > $1.startDate }
    }

    /// 使用现代 Swift 并发 `HKWorkoutRouteQueryDescriptor` 拼接全部路线段（消除数据竞争且不截断多段路线）。
    private func routePoints(for workout: HKWorkout) async throws -> [RoutePoint] {
        let routeDescriptor = HKSampleQueryDescriptor(
            predicates: [.sample(type: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: []
        )
        let routes = try await routeDescriptor.result(for: store)
            .compactMap { $0 as? HKWorkoutRoute }
            .sorted { $0.startDate < $1.startDate }
        guard !routes.isEmpty else { return [] }

        var allLocations: [CLLocation] = []
        for route in routes {
            let query = HKWorkoutRouteQueryDescriptor(route)
            for try await location in query.results(for: store) {
                allLocations.append(location)
            }
        }
        allLocations.sort { $0.timestamp < $1.timestamp }

        let start = workout.startDate
        return GeoMath.thin(points: allLocations.map { loc in
            RoutePoint(
                timestampOffsetSeconds: max(0, loc.timestamp.timeIntervalSince(start)),
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                horizontalAccuracy: loc.horizontalAccuracy,
                altitude: loc.verticalAccuracy >= 0 ? loc.altitude : nil
            )
        })
    }
}
