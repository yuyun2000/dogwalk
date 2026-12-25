import Foundation

/// Family only. Never transmit the device name, serial number or raw machine identifier.
/// Keep the allowlist in sync with Xcode's watchOS simdevicetype productTypes.
public enum WatchFamily: String, Sendable, Codable {
    case ultra = "Ultra", ultra2 = "Ultra 2", ultra3 = "Ultra 3", ultra4 = "Ultra 4"
    case s8 = "Series 8", s9 = "Series 9", s10 = "Series 10", s11 = "Series 11", s12 = "Series 12"
    case se2 = "SE 2", se3 = "SE 3", unknown = "Apple Watch"

    public init(machine: String) {
        switch machine {
        case "Watch6,18": self = .ultra
        case "Watch7,5": self = .ultra2
        case "Watch7,12": self = .ultra3
        case "Watch8,1": self = .ultra4
        case "Watch6,14", "Watch6,15", "Watch6,16", "Watch6,17": self = .s8
        case "Watch7,1", "Watch7,2", "Watch7,3", "Watch7,4": self = .s9
        case "Watch7,8", "Watch7,9", "Watch7,10", "Watch7,11": self = .s10
        case "Watch7,17", "Watch7,18", "Watch7,19", "Watch7,20": self = .s11
        case "Watch8,2", "Watch8,3", "Watch8,4", "Watch8,5": self = .s12
        case "Watch6,10", "Watch6,11", "Watch6,12", "Watch6,13": self = .se2
        case "Watch7,13", "Watch7,14", "Watch7,15", "Watch7,16": self = .se3
        default: self = .unknown
        }
    }

    var isUltra: Bool {
        switch self {
        case .ultra, .ultra2, .ultra3, .ultra4: true
        default: false
        }
    }
}

/// Live-only, never queued. One owner per walk. The companion doesn't create a walk.
public struct SportLease: Codable, Sendable {
    public let id: UUID
    public let start: Date
    public let issued: Date
    public let running: Bool
    /// nil keeps legacy GPS-only leases compatible. Paused walks retain controls.
    public var heartMode: HealthKitWorkoutWriteMode?
    public var phoneState: MirrorWalkLivePayload?
    public var acknowledgement: UUID?
    public var feedback: String?

    public init(id: UUID, start: Date, issued: Date = .now, running: Bool) {
        self.id = id
        self.start = start
        self.issued = issued
        self.running = running
    }

    public func supersedes(_ previous: Self?, now: Date = .now, maxAge: TimeInterval = 10) -> Bool {
        guard start <= issued else { return false }
        let isEnded = phoneState?.state == "ended"
        if let state = phoneState {
            guard state.walkID == id, ["recording", "paused", "ended"].contains(state.state ?? "") else { return false }
        }
        // Allow a delayed "ended" lease delivered via background applicationContext
        // to terminate a matching active companion session cleanly.
        if isEnded, let previous, id == previous.id, start == previous.start, issued > previous.issued {
            return true
        }
        guard abs(issued.timeIntervalSince(now)) <= maxAge else { return false }
        guard let previous else { return true }
        guard issued > previous.issued else { return false }
        if id == previous.id {
            return start == previous.start && (previous.phoneState?.state != "ended" || isEnded)
        }
        // In ordinary mode the phone sends controls without requesting sensors.
        let active = phoneState.map { $0.state == "recording" || $0.state == "paused" } ?? running
        return active && start > previous.start
    }
}

public struct SportFixBatch: Codable, Sendable {
    public let id: UUID
    public let family: WatchFamily
    public let points: [RoutePoint]
    public var pulse: WatchPulse?
    public var energy: WatchEnergy?
    public var energyChunks: [WatchEnergy]?
    public var sessionAverageHeartRate: Double?
    public var needsWorkoutAuthorization: Bool?

    public init(id: UUID, family: WatchFamily, points: [RoutePoint]) {
        self.id = id
        self.family = family
        self.points = points
    }

    /// Rolling, overlapping batches tolerate a dropped message without replaying old fixes.
    public func append(to buffer: inout [RoutePoint], lease: SportLease, now: Date = .now) {
        guard id == lease.id, lease.running, points.count <= 24 else { return }
        for point in points {
            let stamp = lease.start.addingTimeInterval(point.timestampOffsetSeconds)
            guard stamp >= lease.issued, (-2...25).contains(now.timeIntervalSince(stamp)),
                  point.timestampOffsetSeconds > (buffer.last?.timestampOffsetSeconds ?? -1),
                  (0...18).contains(point.horizontalAccuracy),
                  GeoCoordinate(latitude: point.latitude, longitude: point.longitude).isValid else { continue }
            buffer.append(point)
        }
    }
}

/// Delivered live only. A delayed command must never target another walk.
public struct WatchRemoteAction: Codable, Sendable {
    public let id: UUID
    public let walkID: UUID
    public let issued: Date
    public let command: MirrorWalkLivePayload.Command
    public let pauseRequested: Bool?
    public let event: WalkEventDTO?

    public init(walkID: UUID, command: MirrorWalkLivePayload.Command, pauseRequested: Bool? = nil,
                event: WalkEventDTO? = nil, issued: Date = .now) {
        self.id = UUID()
        self.walkID = walkID
        self.issued = issued
        self.command = command
        self.pauseRequested = pauseRequested
        self.event = event
    }
}

public struct RemoteActionGate {
    private var seen = Set<UUID>()
    private var lastPause = Date.distantPast
    public init() {}

    public mutating func accept(_ action: WatchRemoteAction, walkID: UUID, now: Date = .now) -> Bool {
        guard action.walkID == walkID, (-2...10).contains(now.timeIntervalSince(action.issued)),
              !seen.contains(action.id) else { return false }
        switch action.command {
        case .togglePause:
            guard action.pauseRequested != nil, action.issued > lastPause else { return false }
            lastPause = action.issued
        case .logEvent:
            guard action.event?.walkID == walkID else { return false }
        case .endWalk, .discardWalk: break
        }
        seen.insert(action.id)
        return true
    }
}

/// Live WC messages only. The rolling batch may contain the same sample more than once.
public struct WatchPulse: Codable, Sendable {
    public let time: Date
    public let bpm: Double
    public init(time: Date, bpm: Double) {
        self.time = time
        self.bpm = bpm
    }
}

public struct WalkPulseAverage: Sendable {
    private var sum = 0.0
    private var latest: Date?
    public private(set) var count = 0
    public var mean: Double? { count > 0 ? sum / Double(count) : nil }
    public init() {}

    public mutating func ingest(_ batch: SportFixBatch, lease: SportLease, now: Date = .now) {
        guard lease.running, batch.id == lease.id, lease.heartMode != nil, lease.heartMode != .localOnly,
              let sample = batch.pulse, (20...300).contains(sample.bpm),
              sample.time >= lease.issued, sample.time > (latest ?? .distantPast),
              (-2...20).contains(now.timeIntervalSince(sample.time)) else { return }
        sum += sample.bpm
        latest = sample.time
        count += 1
    }
}

/// Cumulative statistics from one unsaved Watch helper workout. Each resume
/// creates its own builder. These messages never enter a route or cloud DTO.
public struct WatchEnergy: Codable, Sendable, Equatable {
    public let start: Date
    public let through: Date
    public let kilocalories: Double

    public init(start: Date, through: Date, kilocalories: Double) {
        self.start = start
        self.through = through
        self.kilocalories = kilocalories
    }
}

public struct WalkEnergy: Sendable {
    public private(set) var segments: [WatchEnergy] = []
    public private(set) var increments: [WatchEnergy] = []
    public init() {}

    public mutating func ingest(_ batch: SportFixBatch, lease: SportLease, now: Date = .now) {
        guard lease.running, batch.id == lease.id, lease.heartMode != nil, lease.heartMode != .localOnly else { return }
        if let chunks = batch.energyChunks, !chunks.isEmpty {
            ingestChunks(chunks, lease: lease, now: now)
            return
        }
        guard let sample = batch.energy,
              sample.start >= lease.issued.addingTimeInterval(-2), sample.through > sample.start,
              (-2...30).contains(now.timeIntervalSince(sample.through)),
              sample.kilocalories.isFinite, sample.kilocalories > 0 else { return }
        if let last = segments.last {
            if sample.start == last.start {
                guard sample.through > last.through, sample.kilocalories >= last.kilocalories else { return }
                let delta = sample.kilocalories - last.kilocalories
                if delta > 0 {
                    increments.append(WatchEnergy(start: last.through, through: sample.through, kilocalories: delta))
                }
                segments[segments.count - 1] = sample
                return
            }
            guard sample.start >= last.through else { return }
        }
        increments.append(sample)
        segments.append(sample)
    }

    /// Ingest fine-grained, non-overlapping active-energy deltas recorded directly on Watch
    /// so brief pocket BLE drops never collapse 20 minutes into a single coarse block.
    public mutating func ingestChunks(_ chunks: [WatchEnergy], lease: SportLease, now: Date = .now) {
        guard lease.running, lease.heartMode != nil, lease.heartMode != .localOnly else { return }
        let earliest = lease.issued.addingTimeInterval(-2)
        for chunk in chunks.sorted(by: { $0.start < $1.start }) {
            guard chunk.start >= earliest, chunk.through > chunk.start,
                  chunk.through <= now.addingTimeInterval(2),
                  chunk.kilocalories.isFinite, chunk.kilocalories > 0 else { continue }
            if let last = increments.last, chunk.start < last.through { continue }
            increments.append(chunk)
            if let lastSeg = segments.last, chunk.start >= lastSeg.through {
                segments[segments.count - 1] = WatchEnergy(
                    start: lastSeg.start,
                    through: chunk.through,
                    kilocalories: lastSeg.kilocalories + chunk.kilocalories
                )
            } else if segments.isEmpty {
                segments.append(chunk)
            }
        }
    }

    public static func uncovered(_ increments: [WatchEnergy], existing: [DateInterval],
                                 window: WalkHealthWindow) -> (additions: [WatchEnergy], partial: Bool) {
        var additions = [WatchEnergy]()
        var partial = false
        let sorted = existing.sorted { $0.start < $1.start }
        for part in increments {
            guard window.includes(part.start, part.through) else { partial = true; continue }
            let overlaps = sorted.filter { $0.start < part.through && $0.end > part.start }
            if overlaps.isEmpty {
                additions.append(part)
            } else {
                var covered = part.start
                for interval in overlaps where interval.start <= covered { covered = max(covered, interval.end) }
                if covered < part.through { partial = true }
            }
        }
        return (additions, partial)
    }
}

/// The walk uses half-open intervals. Never prorate a cumulative sample
/// across a pause or import a manual entry as sensor data.
public struct WalkHealthWindow: Sendable {
    public let start: Date
    public let end: Date
    public let pauses: [DateInterval]

    public init(start: Date, end: Date, pauses: [DateInterval]) {
        self.start = start
        self.end = end
        self.pauses = pauses
    }

    public func includes(_ from: Date, _ to: Date, manual: Bool = false) -> Bool {
        guard !manual, start <= from, from < end, from <= to, to <= end else { return false }
        return !pauses.contains { pause in
            pause.duration > 0 && from < pause.end && (from >= pause.start || to > pause.start)
        }
    }

    public static func isWatch(product: String?, model: String?) -> Bool {
        product?.hasPrefix("Watch") == true || model == "Watch" || model == "Apple Watch"
    }
}

/// Avoid a single missed activation leaving a phone walk unassisted. A live
/// reply, even one without GPS or heart rate, suppresses further launches.
public struct WatchLaunchAttempts: Sendable {
    private var lastAttempt: Date?
    private var attempts = 0
    public private(set) var lastReply: Date?
    public init() {}
    public mutating func received(at now: Date = .now) { lastReply = now }

    /// Allow an immediate wake attempt once delivery fails or the Watch unlocks.
    public mutating func resetCooldownForRecovery() {
        lastAttempt = nil
    }

    public mutating func shouldWake(for lease: SportLease, reachable: Bool, now: Date = .now) -> Bool {
        guard lease.running, lease.heartMode != nil, lease.heartMode != .localOnly,
              attempts < 3, now >= lease.issued,
              now.timeIntervalSince(lastAttempt ?? .distantPast) >= 20 else { return false }
        if let lastReply {
            guard now.timeIntervalSince(lastReply) >= 30 else { return false }
        } else if reachable && now.timeIntervalSince(lease.issued) < 10 { return false }
        lastAttempt = now
        attempts += 1
        return true
    }
}
