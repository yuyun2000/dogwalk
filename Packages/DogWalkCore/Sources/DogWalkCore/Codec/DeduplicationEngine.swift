import Foundation

public struct ExistingWalkFingerprint: Sendable {
    public let id: UUID
    public let hkWorkoutID: UUID?
    public let startDate: Date
    public let endDate: Date
    public let dogIDs: Set<UUID>
    public let startCoordinate: GeoCoordinate?

    public init(
        id: UUID,
        hkWorkoutID: UUID? = nil,
        startDate: Date,
        endDate: Date,
        dogIDs: [UUID] = [],
        startCoordinate: GeoCoordinate? = nil
    ) {
        self.id = id
        self.hkWorkoutID = hkWorkoutID
        self.startDate = startDate
        self.endDate = endDate
        self.dogIDs = Set(dogIDs)
        self.startCoordinate = startCoordinate
    }
}

public enum DuplicateMatch: Equatable, Sendable {
    case exactID(UUID)
    case exactHealthKitID(UUID)
    case timeOverlap(existingID: UUID, overlapRatio: Double)
}

public enum DeduplicationEngine {
    /// 按 UUID、HealthKit UUID 及时间区间交并比 IoU（默认 >= 70%）判定重复。
    /// 多狗家庭同时分头遛不同狗、或两人在相距 >1.5 km 的不同地点同时遛狗时不会误判为重复。
    public static func findDuplicate(
        for candidate: WalkRecordDTO,
        against existing: [ExistingWalkFingerprint],
        overlapThreshold: Double = 0.7,
        checkTimeOverlap: Bool = true
    ) -> DuplicateMatch? {
        for item in existing {
            if item.id == candidate.id {
                return .exactID(item.id)
            }
            if let hk = candidate.hkWorkoutID, let existingHK = item.hkWorkoutID, hk == existingHK {
                return .exactHealthKitID(item.id)
            }
        }

        // 整库恢复时保留原有的不同记录，按时间去重会吞掉不同分卷中的重叠散步。
        guard checkTimeOverlap else { return nil }
        let candDogs = Set(candidate.dogIDs)
        let candCoord: GeoCoordinate? = candidate.points.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) } ?? candidate.bounds?.center

        for item in existing {
            // 若两条记录均明确指定了不同狗狗集合（无交集），不按时间重叠判重
            if !candDogs.isEmpty && !item.dogIDs.isEmpty && candDogs.isDisjoint(with: item.dogIDs) {
                continue
            }
            // 若两条记录均带有效坐标且起点相距 >1500m，不按时间重叠判重
            if let c1 = candCoord, let c2 = item.startCoordinate,
               GeoMath.distanceMeters(from: c1, to: c2) > 1500 {
                continue
            }

            let overlapStart = max(candidate.startDate, item.startDate)
            let overlapEnd = min(candidate.endDate, item.endDate)
            let overlap = overlapEnd.timeIntervalSince(overlapStart)
            guard overlap > 0 else { continue }

            let unionStart = min(candidate.startDate, item.startDate)
            let unionEnd = max(candidate.endDate, item.endDate)
            let unionDuration = max(1, unionEnd.timeIntervalSince(unionStart))
            let iou = overlap / unionDuration
            if iou >= overlapThreshold {
                return .timeOverlap(existingID: item.id, overlapRatio: iou)
            }
        }
        return nil
    }
}
