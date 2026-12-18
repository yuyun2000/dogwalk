import CoreLocation
import DogWalkCore
import Foundation
import HealthKit
import Observation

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

    /// 仅申请本 App 实际读取并展示的最小权限集合（移除了未使用的 activeEnergyBurned）。
    private var readTypes: Set<HKObjectType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.heartRate)
        ]
    }

    private var shareTypes: Set<HKSampleType> {
        [
            HKObjectType.workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.distanceWalkingRunning)
        ]
    }

    func wakeWatchForSport(mode: HealthKitWorkoutWriteMode) {
        guard mode != .localOnly, isAvailable,
              store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = mode == .outdoorWalking ? .walking : .other
        configuration.locationType = .outdoor
        // A failed launch leaves the ongoing phone recording untouched.
        Task { try? await store.startWatchApp(toHandle: configuration) }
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
                    try await routeBuilder.insertRouteData(clLocations)
                    _ = try await routeBuilder.finishRoute(with: workout, metadata: metadata)
                }
            }
            return workout.uuid
        } catch {
            lastError = "写入 Apple 健康失败：\(error.localizedDescription)"
            return nil
        }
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
