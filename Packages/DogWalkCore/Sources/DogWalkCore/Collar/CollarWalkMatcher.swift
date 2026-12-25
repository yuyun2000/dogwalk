import Foundation

/// 项圈回传的狗狗活动强度与融合里程统计（独立于主人步行里程）。
public struct DogCollarActivityMetrics: Codable, Hashable, Equatable, Sendable {
    public var estimatedSteps: Int?
    public var motionOnly: Bool?
    public var includesStepDistance: Bool?
    public var inferredSeconds: Int?
    public var shakeSeconds: Int?
    public var highIntensitySeconds: Int?
    public var leashCorrections: Int?
    /// nil predates per-walk settings. Zero explicitly records free roaming.
    public var leashMeters: Double?
    public var wearerID: UUID?
    public var motionRevision: Int?
    /// One byte per completed collar second. No coordinates or owner signals.
    public var gaitSamples: Data?
    public var collarOffsetSeconds: Double?
    public var fusedDistanceMeters: Double
    public var restSeconds: Int
    public var walkSeconds: Int
    public var trotSeconds: Int
    public var sprintSeconds: Int
    public var sprintCount: Int
    public var maxSpeedMPS: Double
    public var collarDeviceName: String?

    public init(
        fusedDistanceMeters: Double,
        restSeconds: Int,
        walkSeconds: Int,
        trotSeconds: Int,
        sprintSeconds: Int,
        sprintCount: Int,
        maxSpeedMPS: Double,
        collarDeviceName: String? = nil
    ) {
        self.fusedDistanceMeters = fusedDistanceMeters
        self.restSeconds = restSeconds
        self.walkSeconds = walkSeconds
        self.trotSeconds = trotSeconds
        self.sprintSeconds = sprintSeconds
        self.sprintCount = sprintCount
        self.maxSpeedMPS = maxSpeedMPS
        self.collarDeviceName = collarDeviceName
    }

    public var totalActivitySeconds: Int {
        max(0, restSeconds) + max(0, walkSeconds) + max(0, trotSeconds) + max(0, sprintSeconds) + (shakeSeconds ?? 0)
    }

    public var maxSpeedKmh: Double {
        maxSpeedMPS * 3.6
    }
}

/// 现有遛狗记录的轻量匹配候选（供离线项圈会话时间重叠归并与去重使用）。
public struct CollarWalkCandidate: Equatable, Sendable {
    public var id: UUID
    public var startDate: Date
    public var endDate: Date
    public var dogIDs: [UUID]
    public var collarSessionID: UInt32?

    public init(
        id: UUID,
        startDate: Date,
        endDate: Date,
        dogIDs: [UUID],
        collarSessionID: UInt32? = nil
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.dogIDs = dogIDs
        self.collarSessionID = collarSessionID
    }
}

public enum CollarWalkMatchDecision: Equatable, Sendable {
    case alreadySynced(existingWalkID: UUID)
    case attachToExisting(walkID: UUID)
    case createStandaloneWalk
}

public enum CollarWalkMatcher {
    /// 判定离线项圈会话应去重跳过、自动归并进已有记录（如 iPhone / Apple Watch 刚结束的同一次遛狗），
    /// 还是作为独立 `.collar` 遛狗记录入库。
    ///
    /// 归并条件：
    /// 1. 若任意已有记录已关联同一 `collarSessionID` → `.alreadySynced`
    /// 2. 匹配指定 `boundDogID`（未绑定时不限狗）且尚未绑定其他项圈会话的记录中，
    ///    时间重叠占比 ≥ 40% **或** 起止时间差均 ≤ 5 分钟 → 选择最佳重叠记录 `.attachToExisting`
    /// 3. 否则 → `.createStandaloneWalk`
    public static func match(
        session: CollarSessionPayload,
        candidates: [CollarWalkCandidate],
        boundDogID: UUID?,
        overlapThreshold: Double = 0.40,
        boundaryToleranceSeconds: TimeInterval = 300
    ) -> CollarWalkMatchDecision {
        // 1. Exact collarSessionID deduplication across all walks
        if let existing = candidates.first(where: { $0.collarSessionID == session.sessionId }) {
            return .alreadySynced(existingWalkID: existing.id)
        }

        return matchInterval(start: session.startDate, end: session.endDate, candidates: candidates,
                             boundDogID: boundDogID, overlapThreshold: overlapThreshold,
                             boundaryToleranceSeconds: boundaryToleranceSeconds)
    }

    // Reverse arrival order: the watch package arrives after a standalone collar record.
    public static func standaloneTarget(walk: WalkRecordDTO, candidates: [CollarWalkCandidate]) -> UUID? {
        guard walk.source == .watch, !walk.dogIDs.isEmpty else { return nil }
        let matching = candidates.filter {
            $0.collarSessionID != nil && !Set(walk.dogIDs).isDisjoint(with: $0.dogIDs)
        }
        let expected = WatchCollarLink.sessionID(walk.id)
        if let exact = matching.first(where: { $0.collarSessionID == expected }) { return exact.id }
        guard walk.watchCollarDevice == nil else { return nil }
        let open = matching.map {
            CollarWalkCandidate(id: $0.id, startDate: $0.startDate, endDate: $0.endDate, dogIDs: $0.dogIDs)
        }
        if case .attachToExisting(let id) = matchInterval(start: walk.startDate, end: walk.endDate,
            candidates: open, boundDogID: nil, overlapThreshold: 0.40, boundaryToleranceSeconds: 300) {
            return id
        }
        return nil
    }

    private static func matchInterval(start sessionStart: Date, end: Date, candidates: [CollarWalkCandidate],
                                      boundDogID: UUID?, overlapThreshold: Double,
                                      boundaryToleranceSeconds: TimeInterval) -> CollarWalkMatchDecision {
        let sessionEnd = max(sessionStart, end)
        let sessionDuration = max(1.0, sessionEnd.timeIntervalSince(sessionStart))

        struct ScoredMatch {
            let walkID: UUID
            let iou: Double
            let overlapRatio: Double
            let totalBoundaryDiff: TimeInterval
        }

        var bestMatch: ScoredMatch?

        for candidate in candidates {
            // Do not overwrite another collar session already bound to this walk
            if candidate.collarSessionID != nil {
                continue
            }
            // Enforce dog match when a bound dog is configured
            if let boundDogID, !candidate.dogIDs.contains(boundDogID) {
                continue
            }

            let candStart = candidate.startDate
            let candEnd = max(candStart, candidate.endDate)
            let candDuration = max(1.0, candEnd.timeIntervalSince(candStart))

            let overlapStart = max(sessionStart, candStart)
            let overlapEnd = min(sessionEnd, candEnd)
            let overlap = max(0.0, overlapEnd.timeIntervalSince(overlapStart))

            let minDuration = max(1.0, min(sessionDuration, candDuration))
            let overlapRatio = overlap / minDuration

            let unionStart = min(sessionStart, candStart)
            let unionEnd = max(sessionEnd, candEnd)
            let unionDuration = max(1.0, unionEnd.timeIntervalSince(unionStart))
            let iou = overlap / unionDuration

            let startDiff = abs(sessionStart.timeIntervalSince(candStart))
            let endDiff = abs(sessionEnd.timeIntervalSince(candEnd))
            let withinBoundaryTolerance = startDiff <= boundaryToleranceSeconds && endDiff <= boundaryToleranceSeconds

            guard overlapRatio >= overlapThreshold || withinBoundaryTolerance else {
                continue
            }

            let scored = ScoredMatch(
                walkID: candidate.id,
                iou: iou,
                overlapRatio: overlapRatio,
                totalBoundaryDiff: startDiff + endDiff
            )

            if let current = bestMatch {
                if scored.iou > current.iou + 0.0001 ||
                    (abs(scored.iou - current.iou) <= 0.0001 && scored.totalBoundaryDiff < current.totalBoundaryDiff) {
                    bestMatch = scored
                }
            } else {
                bestMatch = scored
            }
        }

        if let bestMatch {
            return .attachToExisting(walkID: bestMatch.walkID)
        }
        return .createStandaloneWalk
    }
}
