import Foundation

/// App Group 共享的轻量首页/小组件/控制中心快照。
public struct WidgetWalkSnapshot: Codable, Sendable {
    public var dogName: String
    public var isPuppyMode: Bool
    public var singleWalkCapMinutes: Int?
    public var dailyGoalMinutes: Int
    public var todayWalkCount: Int
    public var todayActiveSeconds: Int
    public var lastPoopDate: Date?
    public var lastPeeDate: Date?
    public var currentWalkID: UUID?
    public var isWalkingNow: Bool
    public var currentWalkStartDate: Date?
    public var currentWalkDistanceMeters: Double
    public var updatedAt: Date

    public init(
        dogName: String = "狗狗",
        isPuppyMode: Bool = false,
        singleWalkCapMinutes: Int? = nil,
        dailyGoalMinutes: Int = 60,
        todayWalkCount: Int = 0,
        todayActiveSeconds: Int = 0,
        lastPoopDate: Date? = nil,
        lastPeeDate: Date? = nil,
        isWalkingNow: Bool = false,
        currentWalkStartDate: Date? = nil,
        currentWalkDistanceMeters: Double = 0,
        updatedAt: Date = .now
    ) {
        self.dogName = dogName
        self.isPuppyMode = isPuppyMode
        self.singleWalkCapMinutes = singleWalkCapMinutes
        self.dailyGoalMinutes = dailyGoalMinutes
        self.todayWalkCount = todayWalkCount
        self.todayActiveSeconds = todayActiveSeconds
        self.lastPoopDate = lastPoopDate
        self.lastPeeDate = lastPeeDate
        self.isWalkingNow = isWalkingNow
        self.currentWalkStartDate = currentWalkStartDate
        self.currentWalkDistanceMeters = currentWalkDistanceMeters
        self.updatedAt = updatedAt
    }

    /// 跨午夜安全口径：若快照生成于昨日之前，今日次数与时长自动归零，避免次日显示昨日数据。
    public func effectiveTodayWalkCount(at date: Date = .now) -> Int {
        ChineseFormat.calendar.isDate(updatedAt, inSameDayAs: date) ? todayWalkCount : 0
    }

    public func effectiveTodayActiveSeconds(at date: Date = .now) -> Int {
        ChineseFormat.calendar.isDate(updatedAt, inSameDayAs: date) ? todayActiveSeconds : 0
    }

    public func effectiveTodayMinutes(at date: Date = .now) -> Int {
        effectiveTodayActiveSeconds(at: date) / 60
    }

    public static let userDefaultsKey = "dogwalk.widget.snapshot.v1"
    public static let pendingCommandKey = "dogwalk.widget.pendingCommand.v1"

    public static func load(from defaults: UserDefaults? = UserDefaults(suiteName: DogWalkSchema.appGroupID)) -> WidgetWalkSnapshot {
        let store = defaults ?? .standard
        guard let data = store.data(forKey: userDefaultsKey),
              let decoded = try? DogWalkJSON.makeDecoder().decode(WidgetWalkSnapshot.self, from: data) else {
            return WidgetWalkSnapshot()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults? = UserDefaults(suiteName: DogWalkSchema.appGroupID)) {
        let store = defaults ?? .standard
        if let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(self) {
            store.set(data, forKey: Self.userDefaultsKey)
        }
    }
}

/// 跨进程控制命令（由控制中心 / 锁屏小组件 / 快捷指令投递给主 App）。
/// 优先以 App Group 内独立 UUID 文件原子投递，彻底消除跨进程 UserDefaults 读-改-写竞态。
public struct PendingWalkCommand: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case startWalk
        case logPee
        case logPoop
    }

    public var id: UUID
    public var walkID: UUID?
    public var action: Action
    public var dogID: UUID?
    public var stoolScore: Int?
    public var note: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        action: Action,
        walkID: UUID? = nil,
        dogID: UUID? = nil,
        stoolScore: Int? = nil,
        note: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.walkID = walkID
        self.action = action
        self.dogID = dogID
        self.stoolScore = stoolScore
        self.note = note
        self.createdAt = createdAt
    }

    private static func commandDirectoryURL() -> URL? {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DogWalkSchema.appGroupID) else {
            return nil
        }
        let dir = group.appendingPathComponent("PendingCommands", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func enqueue(_ command: PendingWalkCommand, defaults: UserDefaults? = UserDefaults(suiteName: DogWalkSchema.appGroupID)) {
        if let dir = commandDirectoryURL(),
           let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(command) {
            let fileURL = dir.appendingPathComponent("\(command.id.uuidString).json")
            if (try? data.write(to: fileURL, options: .atomic)) != nil { return }
        }
        let store = defaults ?? .standard
        var existing = store.data(forKey: WidgetWalkSnapshot.pendingCommandKey).flatMap {
            try? DogWalkJSON.makeDecoder().decode([PendingWalkCommand].self, from: $0)
        } ?? []
        existing.append(command)
        if let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(existing) {
            store.set(data, forKey: WidgetWalkSnapshot.pendingCommandKey)
        }
    }

    public static func acknowledge(_ id: UUID, defaults: UserDefaults? = UserDefaults(suiteName: DogWalkSchema.appGroupID)) {
        if let dir = commandDirectoryURL() {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id.uuidString).json"))
        }
        let store = defaults ?? .standard
        let key = WidgetWalkSnapshot.pendingCommandKey
        if let data = store.data(forKey: key),
           let commands = try? DogWalkJSON.makeDecoder().decode([PendingWalkCommand].self, from: data),
           let remaining = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(commands.filter { $0.id != id }) {
            store.set(remaining, forKey: key)
        }
    }

    public static func dequeueAll(defaults: UserDefaults? = UserDefaults(suiteName: DogWalkSchema.appGroupID), clear: Bool = true) -> [PendingWalkCommand] {
        var result: [PendingWalkCommand] = []
        let decoder = DogWalkJSON.makeDecoder()

        if let dir = commandDirectoryURL(),
           let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let cmd = try? decoder.decode(PendingWalkCommand.self, from: data) {
                    result.append(cmd)
                }
                if clear {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }

        let store = defaults ?? .standard
        if let data = store.data(forKey: WidgetWalkSnapshot.pendingCommandKey),
           let decoded = try? decoder.decode([PendingWalkCommand].self, from: data) {
            result.append(contentsOf: decoded)
        }
        if clear {
            store.removeObject(forKey: WidgetWalkSnapshot.pendingCommandKey)
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

public struct DogWalkActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var elapsedSeconds: Int
        /// 非暂停时传入「等效计时起点」（`Date.now - elapsedSeconds`），供 Widget 用原生 `Text(timerInterval:)` 零轮询丝滑走字。
        public var timerReferenceDate: Date?
        public var distanceMeters: Double
        public var isPaused: Bool
        public var peeCount: Int
        public var poopCount: Int
        public var isOverPuppyCap: Bool
        public var sourceLabel: String

        public init(
            elapsedSeconds: Int,
            timerReferenceDate: Date? = nil,
            distanceMeters: Double,
            isPaused: Bool,
            peeCount: Int,
            poopCount: Int,
            isOverPuppyCap: Bool,
            sourceLabel: String
        ) {
            self.elapsedSeconds = elapsedSeconds
            self.timerReferenceDate = timerReferenceDate
            self.distanceMeters = distanceMeters
            self.isPaused = isPaused
            self.peeCount = peeCount
            self.poopCount = poopCount
            self.isOverPuppyCap = isOverPuppyCap
            self.sourceLabel = sourceLabel
        }
    }

    public var walkID: UUID
    public var dogName: String
    public var startDate: Date
    public var puppyCapMinutes: Int?

    public init(walkID: UUID, dogName: String, startDate: Date, puppyCapMinutes: Int?) {
        self.walkID = walkID
        self.dogName = dogName
        self.startDate = startDate
        self.puppyCapMinutes = puppyCapMinutes
    }
}
#endif
