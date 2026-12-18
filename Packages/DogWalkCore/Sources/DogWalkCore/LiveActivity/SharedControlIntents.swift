import Foundation

public extension WalkEventDTO {
    /// Older phones reject a new enum value. A missing reaction already means unconfirmed.
    var forCompanion: WalkEventDTO {
        guard reaction == .pending else { return self }
        var copy = self
        copy.reaction = nil
        return copy
    }
}

/// Watch ↔ iPhone 镜像通道（`HKWorkoutSession.sendToRemoteWorkoutSession` 与 `WCSession`）共用状态包。
public struct MirrorWalkLivePayload: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case watchState
        case phoneCommand
    }

    public enum Command: String, Codable, Sendable {
        case togglePause
        case endWalk
        case discardWalk
        case logEvent
    }

    /// Absent on older watches. Never start companion GPS from a stale state.
    public var stepCount: Int?
    public var estimatedDistance: Bool?
    public var discarded: Bool?
    public var sportRecording: Bool?
    public var sentAt: Date?
    // ISO-8601 export rounds dates to seconds. Retain sub-second alignment for sport fixes.
    public var sportStartEpoch: Double?
    public var sportSignalEpoch: Double?
    public var sportBreaks: [Double]?
    public var watchFamily: String?
    public var watchCollarDevice: String?
    public var kind: Kind
    public var walkID: UUID?
    public var state: String?
    public var startDate: Date?
    public var elapsedSeconds: Int?
    public var distanceMeters: Double?
    public var dogID: UUID?
    public var dogName: String?
    public var puppyCapMinutes: Int?
    public var events: [WalkEventDTO]?
    public var command: Command?
    public var singleEvent: WalkEventDTO?
    public var finishNote: String?
    /// Both transports carry the same desired state and ordering stamp.
    public var pauseRequested: Bool?
    public var commandTime: TimeInterval?

    public init(
        kind: Kind,
        walkID: UUID? = nil,
        state: String? = nil,
        startDate: Date? = nil,
        elapsedSeconds: Int? = nil,
        distanceMeters: Double? = nil,
        dogID: UUID? = nil,
        dogName: String? = nil,
        puppyCapMinutes: Int? = nil,
        events: [WalkEventDTO]? = nil,
        command: Command? = nil,
        singleEvent: WalkEventDTO? = nil,
        finishNote: String? = nil,
        pauseRequested: Bool? = nil,
        commandTime: TimeInterval? = nil
    ) {
        self.kind = kind
        self.walkID = walkID
        self.state = state
        self.startDate = startDate
        self.elapsedSeconds = elapsedSeconds
        self.distanceMeters = distanceMeters
        self.dogID = dogID
        self.dogName = dogName
        self.puppyCapMinutes = puppyCapMinutes
        self.events = events
        self.command = command
        self.singleEvent = singleEvent
        self.finishNote = finishNote
        self.pauseRequested = pauseRequested
        self.commandTime = commandTime
    }
}

/// A repeated or late pause command must not toggle the watch back.
public struct WatchPauseControl: Sendable {
    private var latestCommandTime: TimeInterval?
    public init() {}

    public mutating func shouldChange(_ message: MirrorWalkLivePayload, isPaused: Bool) -> Bool {
        guard message.kind == .phoneCommand, message.command == .togglePause else { return false }
        if let time = message.commandTime {
            guard time.isFinite, latestCommandTime.map({ time > $0 }) ?? true else { return false }
            latestCommandTime = time
        }
        // Older companion apps sent only a toggle.
        return message.pauseRequested.map { $0 != isPaused } ?? true
    }
}

#if os(iOS) && canImport(AppIntents)
import AppIntents
import WidgetKit

/// 双 Target 共享控制中心 / 锁屏小组件 / Live Activity 交互意图。
/// 置于 DogWalkCore 确保 `DogWalk` 与 `DogWalkWidgets` 均包含同一符号，解决 iOS 18+/26 控制中心唤起主 App 的 Target 归属要求。

public struct WidgetStartWalkControlIntent: AppIntent {
    public static let title: LocalizedStringResource = "开始遛狗"
    public static let description = IntentDescription("一键打开「带狗去」并开始记录遛狗轨迹。")
    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        PendingWalkCommand.enqueue(PendingWalkCommand(action: .startWalk))
        return .result()
    }
}

public struct WidgetLogPeeControlIntent: AppIntent {
    public static let title: LocalizedStringResource = "快捷记尿尿"
    public static let description = IntentDescription("无需解锁进入 App，直接记录一次狗狗尿尿。")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        PendingWalkCommand.enqueue(PendingWalkCommand(action: .logPee))
        var snap = WidgetWalkSnapshot.load()
        snap.lastPeeDate = .now
        snap.updatedAt = .now
        snap.save()
        WidgetCenter.shared.reloadAllTimelines()
        Self.postDarwinNotification()
        return .result()
    }

    static func postDarwinNotification() {
        let name = CFNotificationName("com.yunxuanwu.dogwalk.pendingCommand" as CFString)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
    }
}

public struct WidgetLogPoopControlIntent: AppIntent {
    public static let title: LocalizedStringResource = "快捷记便便"
    public static let description = IntentDescription("无需解锁进入 App，直接记录一次狗狗便便。")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        PendingWalkCommand.enqueue(PendingWalkCommand(action: .logPoop))
        var snap = WidgetWalkSnapshot.load()
        snap.lastPoopDate = .now
        snap.updatedAt = .now
        snap.save()
        WidgetCenter.shared.reloadAllTimelines()
        WidgetLogPeeControlIntent.postDarwinNotification()
        return .result()
    }
}
#endif
