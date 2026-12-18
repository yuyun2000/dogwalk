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
    public var phoneState: MirrorWalkLivePayload?
    public var acknowledgement: UUID?
    public var feedback: String?

    public init(id: UUID, start: Date, issued: Date = .now, running: Bool) {
        self.id = id
        self.start = start
        self.issued = issued
        self.running = running
    }

    public func supersedes(_ previous: Self?, now: Date = .now) -> Bool {
        guard start <= issued, abs(issued.timeIntervalSince(now)) <= 10 else { return false }
        guard let previous else { return true }
        guard issued > previous.issued else { return false }
        if id == previous.id { return start == previous.start }
        return (running || phoneState?.state == "paused") && start > previous.start
    }
}

public struct SportFixBatch: Codable, Sendable {
    public let id: UUID
    public let family: WatchFamily
    public let points: [RoutePoint]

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
