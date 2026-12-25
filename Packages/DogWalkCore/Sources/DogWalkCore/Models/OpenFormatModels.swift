import Foundation

public enum DogWalkSchema {
    public static let version = "1.0"
    public static let workoutWalkIDMetadataKey = "com.yunxuanwu.dogwalk.walkID"
    public static let workoutDogIDsMetadataKey = "com.yunxuanwu.dogwalk.dogIDs"
    public static let appGroupID = "group.com.yunxuanwu.dogwalk"
    public static let iCloudContainerID = "iCloud.com.yunxuanwu.dogwalk"
}

public enum EnergyLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: "低能量（如法斗、巴哥）"
        case .medium: "中等能量（如柯基、柴犬、贵宾）"
        case .high: "高能量（如边牧、哈士奇、金毛）"
        }
    }

    public var shortName: String {
        switch self {
        case .low: "低能量"
        case .medium: "中等能量"
        case .high: "高能量"
        }
    }

    public var defaultAdultDailyMinutes: Int {
        switch self {
        case .low: 40
        case .medium: 60
        case .high: 90
        }
    }

    /// 中大型高能量犬骨骼闭合较晚，默认幼犬保护模式延至 15 月龄。
    public var puppyProtectionMonths: Int {
        switch self {
        case .low: 12
        case .medium: 12
        case .high: 15
        }
    }
}

public enum WalkSource: String, Codable, CaseIterable, Sendable {
    case watch
    case phone
    case importFile = "import"
    case healthKit = "healthkit"
    case collar = "collar"

    public var displayName: String {
        switch self {
        case .watch: "Apple Watch"
        case .phone: "iPhone"
        case .importFile: "文件导入"
        case .healthKit: "Apple 健康"
        case .collar: "项圈离线"
        }
    }
}

public enum WalkEventType: String, Codable, CaseIterable, Sendable {
    case pee
    case poop
    case social
    case photo
    case note

    public var displayName: String {
        switch self {
        case .pee: "尿尿"
        case .poop: "便便"
        case .social: "社会化"
        case .photo: "照片"
        case .note: "备注"
        }
    }

    public var systemImage: String {
        switch self {
        case .pee: "drop.fill"
        case .poop: "leaf.fill"
        case .social: "sparkles"
        case .photo: "camera.fill"
        case .note: "note.text"
        }
    }
}

public enum SocialReaction: String, Codable, CaseIterable, Sendable, Identifiable {
    case pending
    case calm
    case curious
    case afraid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pending: "待确认"
        case .calm: "平静"
        case .curious: "好奇"
        case .afraid: "害怕紧张"
        }
    }

    public var isPositive: Bool {
        self == .calm || self == .curious
    }

    /// 快捷打点只证明遇见了该对象。没有选择反应时，留待主人确认。
    public static func recorded(for type: WalkEventType, choice: SocialReaction?) -> SocialReaction? {
        type == .social ? (choice ?? .pending) : nil
    }
}

public struct StoolScoreInfo: Sendable {
    public let score: Int
    public let label: String
    public let summary: String

    public static let all: [StoolScoreInfo] = [
        .init(score: 1, label: "1 极硬颗粒", summary: "干硬、分颗，可能饮水不足或便秘"),
        .init(score: 2, label: "2 理想成型", summary: "干爽成型、拾取无残留（最佳）"),
        .init(score: 3, label: "3 略软成型", summary: "表面微湿但仍完整成型（正常）"),
        .init(score: 4, label: "4 偏软易沾", summary: "落地略有塌陷，拾取容易留痕"),
        .init(score: 5, label: "5 软泥状", summary: "偏湿软团块，建议留意饮食或受凉"),
        .init(score: 6, label: "6 糊状不成型", summary: "稀糊状，建议减少零食观察"),
        .init(score: 7, label: "7 水样稀便", summary: "明显腹泻，持续出现建议咨询兽医")
    ]

    public static func info(for score: Int) -> StoolScoreInfo? {
        all.first { $0.score == score }
    }
}

public struct RoutePoint: Codable, Hashable, Sendable {
    public var timestampOffsetSeconds: Double
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    public var altitude: Double?

    public init(
        timestampOffsetSeconds: Double,
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double = 10,
        altitude: Double? = nil
    ) {
        self.timestampOffsetSeconds = timestampOffsetSeconds
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude
    }
}

public struct GeoCoordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude)
    }
}

public struct GeoBounds: Codable, Hashable, Sendable {
    public var minLat: Double
    public var maxLat: Double
    public var minLon: Double
    public var maxLon: Double

    public init(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
        self.minLat = minLat
        self.maxLat = maxLat
        self.minLon = minLon
        self.maxLon = maxLon
    }

    public var center: GeoCoordinate {
        GeoCoordinate(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
    }
}

public struct DogProfileDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var breed: String
    public var birthday: Date?
    public var energyLevel: EnergyLevel
    public var customDailyGoalMinutes: Int?
    public var customPuppyCapMinutes: Int?
    public var avatarFilename: String?
    public var avatarDataBase64: String?
    public var avatarMediaPath: String?

    public init(
        id: UUID = UUID(),
        name: String,
        breed: String = "",
        birthday: Date? = nil,
        energyLevel: EnergyLevel = .high,
        customDailyGoalMinutes: Int? = nil,
        customPuppyCapMinutes: Int? = nil,
        avatarFilename: String? = nil,
        avatarDataBase64: String? = nil,
        avatarMediaPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.breed = breed
        self.birthday = birthday
        self.energyLevel = energyLevel
        self.customDailyGoalMinutes = customDailyGoalMinutes
        self.customPuppyCapMinutes = customPuppyCapMinutes
        self.avatarFilename = avatarFilename
        self.avatarDataBase64 = avatarDataBase64
        self.avatarMediaPath = avatarMediaPath
    }
}

public struct WalkerDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isMe: Bool

    public init(id: UUID = UUID(), name: String, isMe: Bool = false) {
        self.id = id
        self.name = name
        self.isMe = isMe
    }
}

public struct WalkEventDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// 可空：遛狗中打点绑定 walkID；在家/阳台通过快捷指令或控制中心独立记录时为空。
    public var walkID: UUID?
    public var type: WalkEventType
    public var timestamp: Date
    public var latitude: Double?
    public var longitude: Double?
    public var stoolScore: Int?
    public var dogID: UUID?
    public var socialItemID: UUID?
    public var reaction: SocialReaction?
    public var note: String?

    public init(
        id: UUID = UUID(),
        walkID: UUID? = nil,
        type: WalkEventType,
        timestamp: Date = .now,
        latitude: Double? = nil,
        longitude: Double? = nil,
        stoolScore: Int? = nil,
        dogID: UUID? = nil,
        socialItemID: UUID? = nil,
        reaction: SocialReaction? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.walkID = walkID
        self.type = type
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.stoolScore = stoolScore
        self.dogID = dogID
        self.socialItemID = socialItemID
        self.reaction = reaction
        self.note = note
    }
}

public struct WalkRecordDTO: Codable, Hashable, Identifiable, Sendable {
    public var schemaVersion: String
    public var id: UUID
    public var startDate: Date
    public var endDate: Date
    public var activeSeconds: Int
    public var distanceMeters: Double
    public var stepCount: Int?
    public var estimatedDistance: Bool?
    public var averageHeartRate: Double?
    public var source: WalkSource
    public var walkerID: UUID?
    public var walkerName: String
    public var hkWorkoutID: UUID?
    public var dogIDs: [UUID]
    public var tripID: UUID?
    public var placeName: String?
    public var placeEdited: Bool?
    public var cityName: String?
    public var note: String?
    public var events: [WalkEventDTO]
    public var points: [RoutePoint]
    public var bounds: GeoBounds?
    public var photoAssetIDs: [String]?
    public var inlinePhotosBase64: [String]?
    public var inlinePhotoMediaPaths: [String]?
    public var updatedAt: Date
    public var dogPoints: [RoutePoint]?
    public var dogDistanceMeters: Double?
    public var dogActivity: DogCollarActivityMetrics?
    // A control intent is not evidence that collar data was imported.
    public var watchCollarDevice: String?
    public var collarSessionID: UInt32?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case startDate
        case endDate
        case activeSeconds
        case distanceMeters
        case stepCount, estimatedDistance
        case averageHeartRate
        case source
        case walkerID
        case walkerName
        case hkWorkoutID
        case dogIDs
        case tripID
        case placeName, placeEdited
        case cityName
        case note
        case events
        case points
        case bounds
        case photoAssetIDs
        case inlinePhotosBase64
        case inlinePhotoMediaPaths
        case updatedAt
        case dogPoints
        case dogDistanceMeters
        case dogActivity
        case watchCollarDevice, collarSessionID
    }

    public init(
        schemaVersion: String = DogWalkSchema.version,
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        activeSeconds: Int,
        distanceMeters: Double,
        stepCount: Int? = nil,
        estimatedDistance: Bool? = nil,
        averageHeartRate: Double? = nil,
        source: WalkSource,
        walkerID: UUID? = nil,
        walkerName: String = "我",
        hkWorkoutID: UUID? = nil,
        dogIDs: [UUID] = [],
        tripID: UUID? = nil,
        placeName: String? = nil,
        placeEdited: Bool? = nil,
        cityName: String? = nil,
        note: String? = nil,
        events: [WalkEventDTO] = [],
        points: [RoutePoint] = [],
        bounds: GeoBounds? = nil,
        photoAssetIDs: [String]? = nil,
        inlinePhotosBase64: [String]? = nil,
        inlinePhotoMediaPaths: [String]? = nil,
        updatedAt: Date = .now,
        dogPoints: [RoutePoint]? = nil,
        dogDistanceMeters: Double? = nil,
        dogActivity: DogCollarActivityMetrics? = nil,
        collarSessionID: UInt32? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.activeSeconds = activeSeconds
        self.distanceMeters = distanceMeters
        self.stepCount = stepCount
        self.estimatedDistance = estimatedDistance
        self.averageHeartRate = averageHeartRate
        self.source = source
        self.walkerID = walkerID
        self.walkerName = walkerName
        self.hkWorkoutID = hkWorkoutID
        self.dogIDs = dogIDs
        self.tripID = tripID
        self.placeName = placeName
        self.placeEdited = placeEdited
        self.cityName = cityName
        self.note = note
        self.events = events
        self.points = points
        self.bounds = bounds
        self.photoAssetIDs = photoAssetIDs
        self.inlinePhotosBase64 = inlinePhotosBase64
        self.inlinePhotoMediaPaths = inlinePhotoMediaPaths
        self.updatedAt = updatedAt
        self.dogPoints = dogPoints
        self.dogDistanceMeters = dogDistanceMeters
        self.dogActivity = dogActivity
        self.collarSessionID = collarSessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(String.self, forKey: .schemaVersion) ?? DogWalkSchema.version
        self.id = try c.decode(UUID.self, forKey: .id)
        self.startDate = try c.decode(Date.self, forKey: .startDate)
        self.endDate = try c.decode(Date.self, forKey: .endDate)
        self.activeSeconds = try c.decode(Int.self, forKey: .activeSeconds)
        self.distanceMeters = try c.decode(Double.self, forKey: .distanceMeters)
        self.stepCount = try c.decodeIfPresent(Int.self, forKey: .stepCount)
        self.estimatedDistance = try c.decodeIfPresent(Bool.self, forKey: .estimatedDistance)
        self.averageHeartRate = try c.decodeIfPresent(Double.self, forKey: .averageHeartRate)
        self.source = try c.decode(WalkSource.self, forKey: .source)
        self.walkerID = try c.decodeIfPresent(UUID.self, forKey: .walkerID)
        self.walkerName = try c.decodeIfPresent(String.self, forKey: .walkerName) ?? "我"
        self.hkWorkoutID = try c.decodeIfPresent(UUID.self, forKey: .hkWorkoutID)
        self.dogIDs = try c.decodeIfPresent([UUID].self, forKey: .dogIDs) ?? []
        self.tripID = try c.decodeIfPresent(UUID.self, forKey: .tripID)
        self.placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        self.placeEdited = try c.decodeIfPresent(Bool.self, forKey: .placeEdited)
        self.cityName = try c.decodeIfPresent(String.self, forKey: .cityName)
        self.note = try c.decodeIfPresent(String.self, forKey: .note)
        self.events = try c.decodeIfPresent([WalkEventDTO].self, forKey: .events) ?? []
        self.points = try c.decodeIfPresent([RoutePoint].self, forKey: .points) ?? []
        self.bounds = try c.decodeIfPresent(GeoBounds.self, forKey: .bounds)
        self.photoAssetIDs = try c.decodeIfPresent([String].self, forKey: .photoAssetIDs)
        self.inlinePhotosBase64 = try c.decodeIfPresent([String].self, forKey: .inlinePhotosBase64)
        self.inlinePhotoMediaPaths = try c.decodeIfPresent([String].self, forKey: .inlinePhotoMediaPaths)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.endDate
        self.dogPoints = try c.decodeIfPresent([RoutePoint].self, forKey: .dogPoints)
        self.dogDistanceMeters = try c.decodeIfPresent(Double.self, forKey: .dogDistanceMeters)
        self.dogActivity = try c.decodeIfPresent(DogCollarActivityMetrics.self, forKey: .dogActivity)
        self.watchCollarDevice = try c.decodeIfPresent(String.self, forKey: .watchCollarDevice)
        self.collarSessionID = try c.decodeIfPresent(UInt32.self, forKey: .collarSessionID)
    }

    public var durationMinutes: Double {
        Double(activeSeconds) / 60.0
    }
}

public struct TripEntryDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var day: Date
    public var text: String
    public var photoAssetIDs: [String]
    public var inlinePhotosBase64: [String]?
    public var inlinePhotoMediaPaths: [String]?

    public init(
        id: UUID = UUID(),
        day: Date,
        text: String,
        photoAssetIDs: [String] = [],
        inlinePhotosBase64: [String]? = nil,
        inlinePhotoMediaPaths: [String]? = nil
    ) {
        self.id = id
        self.day = day
        self.text = text
        self.photoAssetIDs = photoAssetIDs
        self.inlinePhotosBase64 = inlinePhotosBase64
        self.inlinePhotoMediaPaths = inlinePhotoMediaPaths
    }
}

public struct TripDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var startDate: Date
    public var endDate: Date
    public var city: String?
    public var coverAssetID: String?
    public var note: String?
    public var walkIDs: [UUID]
    public var entries: [TripEntryDTO]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        startDate: Date,
        endDate: Date,
        city: String? = nil,
        coverAssetID: String? = nil,
        note: String? = nil,
        walkIDs: [UUID] = [],
        entries: [TripEntryDTO] = [],
        updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.city = city
        self.coverAssetID = coverAssetID
        self.note = note
        self.walkIDs = walkIDs
        self.entries = entries
        self.updatedAt = updatedAt
    }
}

public struct WeightEntryDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var dogID: UUID
    public var date: Date
    public var kg: Double
    public var note: String?

    public init(id: UUID = UUID(), dogID: UUID, date: Date = .now, kg: Double, note: String? = nil) {
        self.id = id
        self.dogID = dogID
        self.date = date
        self.kg = kg
        self.note = note
    }
}

public struct SocialItemDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var category: String
    public var title: String
    public var builtin: Bool

    public init(id: UUID = UUID(), category: String, title: String, builtin: Bool = true) {
        self.id = id
        self.category = category
        self.title = title
        self.builtin = builtin
    }
}

public struct SocialExposureDTO: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var dogID: UUID
    public var itemID: UUID
    public var date: Date
    public var reaction: SocialReaction
    public var walkID: UUID?
    public var note: String?

    public init(
        id: UUID = UUID(),
        dogID: UUID,
        itemID: UUID,
        date: Date = .now,
        reaction: SocialReaction,
        walkID: UUID? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.dogID = dogID
        self.itemID = itemID
        self.date = date
        self.reaction = reaction
        self.walkID = walkID
        self.note = note
    }
}

/// 整库备份中附带的应用配置快照（常住地、主题布局、提醒与隐私偏好）。
public struct AppBackupSettingsDTO: Codable, Hashable, Sendable {
    public var selectedDogID: UUID?
    public var homeLatitude: Double?
    public var homeLongitude: Double?
    public var homeLabel: String
    public var tripDistanceThresholdKm: Double
    public var hkWriteMode: HealthKitWorkoutWriteMode
    public var weatherTipEnabled: Bool
    public var autoEndGuardEnabled: Bool
    public var unwalkedReminderEnabled: Bool
    public var unwalkedReminderHour: Int
    public var unwalkedReminderMinute: Int
    public var poopOverdueReminderEnabled: Bool
    public var poopOverdueHours: Int
    public var puppyCapAlertEnabled: Bool
    public var uiLayout: AgentUILayoutSpec
    public var agentPrivacy: AgentPrivacySettings

    public init(
        selectedDogID: UUID? = nil,
        homeLatitude: Double? = nil,
        homeLongitude: Double? = nil,
        homeLabel: String = "",
        tripDistanceThresholdKm: Double = 30,
        hkWriteMode: HealthKitWorkoutWriteMode = .otherProtectVO2,
        weatherTipEnabled: Bool = true,
        autoEndGuardEnabled: Bool = true,
        unwalkedReminderEnabled: Bool = false,
        unwalkedReminderHour: Int = 20,
        unwalkedReminderMinute: Int = 0,
        poopOverdueReminderEnabled: Bool = false,
        poopOverdueHours: Int = 14,
        puppyCapAlertEnabled: Bool = true,
        uiLayout: AgentUILayoutSpec = .default,
        agentPrivacy: AgentPrivacySettings = AgentPrivacySettings()
    ) {
        self.selectedDogID = selectedDogID
        self.homeLatitude = homeLatitude
        self.homeLongitude = homeLongitude
        self.homeLabel = homeLabel
        self.tripDistanceThresholdKm = tripDistanceThresholdKm
        self.hkWriteMode = hkWriteMode
        self.weatherTipEnabled = weatherTipEnabled
        self.autoEndGuardEnabled = autoEndGuardEnabled
        self.unwalkedReminderEnabled = unwalkedReminderEnabled
        self.unwalkedReminderHour = unwalkedReminderHour
        self.unwalkedReminderMinute = unwalkedReminderMinute
        self.poopOverdueReminderEnabled = poopOverdueReminderEnabled
        self.poopOverdueHours = poopOverdueHours
        self.puppyCapAlertEnabled = puppyCapAlertEnabled
        self.uiLayout = uiLayout
        self.agentPrivacy = agentPrivacy
    }
}

/// 统一的交换包格式：同时服务于 Watch -> iPhone transferFile、多人 `.dogwalk` 分享与全量备份恢复。
public struct DogWalkTransferEnvelope: Codable, Sendable {
    public var schemaVersion: String
    public var exportedAt: Date
    public var appName: String
    public var isFullBackup: Bool?
    public var dogs: [DogProfileDTO]
    public var walkers: [WalkerDTO]
    public var walks: [WalkRecordDTO]
    public var standaloneEvents: [WalkEventDTO]
    public var trips: [TripDTO]
    public var weights: [WeightEntryDTO]
    public var socialItems: [SocialItemDTO]
    public var socialExposures: [SocialExposureDTO]
    public var settings: AppBackupSettingsDTO?

    public init(
        schemaVersion: String = DogWalkSchema.version,
        exportedAt: Date = .now,
        appName: String = "带狗去",
        isFullBackup: Bool? = nil,
        dogs: [DogProfileDTO] = [],
        walkers: [WalkerDTO] = [],
        walks: [WalkRecordDTO] = [],
        standaloneEvents: [WalkEventDTO] = [],
        trips: [TripDTO] = [],
        weights: [WeightEntryDTO] = [],
        socialItems: [SocialItemDTO] = [],
        socialExposures: [SocialExposureDTO] = [],
        settings: AppBackupSettingsDTO? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appName = appName
        self.isFullBackup = isFullBackup
        self.dogs = dogs
        self.walkers = walkers
        self.walks = walks
        self.standaloneEvents = standaloneEvents
        self.trips = trips
        self.weights = weights
        self.socialItems = socialItems
        self.socialExposures = socialExposures
        self.settings = settings
    }
}

public enum AgentPrivacyMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case homeRadius
    case placeNameOnly
    case exact

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .homeRadius: "隐藏家附近隐私区（推荐）"
        case .placeNameOnly: "仅导出地点名，不导出经纬度"
        case .exact: "完整原始坐标（仅建议纯本地 Agent）"
        }
    }

    public var detailText: String {
        switch self {
        case .homeRadius: "自动裁掉距离家半径内的轨迹点并隐藏该区域事件坐标与门牌；未设常住地时安全降级为仅导出城市。"
        case .placeNameOnly: "只输出城市、公园名、时长与距离，不生成 GPX 坐标点。"
        case .exact: "保留完整 GPS 轨迹与坐标，请注意所选文件夹及模型隐私。"
        }
    }
}

public struct AgentPrivacySettings: Codable, Hashable, Sendable {
    public var mode: AgentPrivacyMode
    public var homeCenter: GeoCoordinate?
    public var homeRadiusMeters: Double
    public var includeRoutes: Bool
    public var includePottyEvents: Bool
    public var includeWeights: Bool
    public var includeSocialization: Bool
    public var includeTrips: Bool

    public init(
        mode: AgentPrivacyMode = .homeRadius,
        homeCenter: GeoCoordinate? = nil,
        homeRadiusMeters: Double = 200,
        includeRoutes: Bool = true,
        includePottyEvents: Bool = true,
        includeWeights: Bool = true,
        includeSocialization: Bool = true,
        includeTrips: Bool = true
    ) {
        self.mode = mode
        self.homeCenter = homeCenter
        self.homeRadiusMeters = homeRadiusMeters
        self.includeRoutes = includeRoutes
        self.includePottyEvents = includePottyEvents
        self.includeWeights = includeWeights
        self.includeSocialization = includeSocialization
        self.includeTrips = includeTrips
    }
}

public struct AgentManifest: Codable, Sendable {
    public var schemaVersion: String
    public var appName: String
    public var exportedAt: Date
    public var privacyMode: AgentPrivacyMode
    public var effectivePrivacyMode: AgentPrivacyMode?
    public var homeRedactionRadiusMeters: Double?
    public var includedCategories: [String]
    public var walkCount: Int
    public var dogCount: Int

    public init(
        schemaVersion: String = DogWalkSchema.version,
        appName: String = "带狗去",
        exportedAt: Date = .now,
        privacyMode: AgentPrivacyMode,
        effectivePrivacyMode: AgentPrivacyMode? = nil,
        homeRedactionRadiusMeters: Double?,
        includedCategories: [String],
        walkCount: Int,
        dogCount: Int
    ) {
        self.schemaVersion = schemaVersion
        self.appName = appName
        self.exportedAt = exportedAt
        self.privacyMode = privacyMode
        self.effectivePrivacyMode = effectivePrivacyMode ?? privacyMode
        self.homeRedactionRadiusMeters = homeRedactionRadiusMeters
        self.includedCategories = includedCategories
        self.walkCount = walkCount
        self.dogCount = dogCount
    }
}

public struct AgentIndexEntry: Codable, Hashable, Sendable {
    public var walkID: UUID
    public var startDate: Date
    public var activeSeconds: Int
    public var distanceMeters: Double
    public var placeName: String?
    public var cityName: String?
    public var walkerName: String
    public var dogIDs: [UUID]
    public var jsonPath: String
    public var markdownPath: String
    public var gpxPath: String?
    public var updatedAt: Date

    public init(
        walkID: UUID,
        startDate: Date,
        activeSeconds: Int,
        distanceMeters: Double,
        placeName: String?,
        cityName: String?,
        walkerName: String,
        dogIDs: [UUID],
        jsonPath: String,
        markdownPath: String,
        gpxPath: String?,
        updatedAt: Date
    ) {
        self.walkID = walkID
        self.startDate = startDate
        self.activeSeconds = activeSeconds
        self.distanceMeters = distanceMeters
        self.placeName = placeName
        self.cityName = cityName
        self.walkerName = walkerName
        self.dogIDs = dogIDs
        self.jsonPath = jsonPath
        self.markdownPath = markdownPath
        self.gpxPath = gpxPath
        self.updatedAt = updatedAt
    }
}

public struct AgentIndex: Codable, Sendable {
    public var schemaVersion: String
    public var updatedAt: Date
    public var walks: [AgentIndexEntry]

    public init(schemaVersion: String = DogWalkSchema.version, updatedAt: Date = .now, walks: [AgentIndexEntry]) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.walks = walks
    }
}

public struct AgentDailyStat: Codable, Hashable, Sendable {
    public var dayKey: String
    public var walkCount: Int
    public var totalActiveSeconds: Int
    public var totalDistanceMeters: Double
    public var peeCount: Int
    public var poopCount: Int

    public init(
        dayKey: String,
        walkCount: Int,
        totalActiveSeconds: Int,
        totalDistanceMeters: Double,
        peeCount: Int,
        poopCount: Int
    ) {
        self.dayKey = dayKey
        self.walkCount = walkCount
        self.totalActiveSeconds = totalActiveSeconds
        self.totalDistanceMeters = totalDistanceMeters
        self.peeCount = peeCount
        self.poopCount = poopCount
    }
}

/// Agent 唯一可写出的 inbox 提议草案，必须由用户在 App 内手动确认采纳。
public struct AgentInboxProposal: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case walkEvent
        case weight
        case tripNote
        case walkNote
        case uiLayout
    }

    public var id: UUID
    public var createdAt: Date
    public var proposedBy: String
    public var kind: Kind
    public var dogID: UUID?
    public var walkID: UUID?
    public var tripID: UUID?
    public var eventType: WalkEventType?
    public var stoolScore: Int?
    public var weightKg: Double?
    public var text: String?
    public var uiLayout: AgentUILayoutSpec?
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        proposedBy: String,
        kind: Kind,
        dogID: UUID? = nil,
        walkID: UUID? = nil,
        tripID: UUID? = nil,
        eventType: WalkEventType? = nil,
        stoolScore: Int? = nil,
        weightKg: Double? = nil,
        text: String? = nil,
        uiLayout: AgentUILayoutSpec? = nil,
        timestamp: Date = .now
    ) {
        self.id = id
        self.createdAt = createdAt
        self.proposedBy = proposedBy
        self.kind = kind
        self.dogID = dogID
        self.walkID = walkID
        self.tripID = tripID
        self.eventType = eventType
        self.stoolScore = stoolScore
        self.weightKg = weightKg
        self.text = text
        self.uiLayout = uiLayout
        self.timestamp = timestamp
    }
}

public enum DogWalkJSON {
    private static let fractionalISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standardISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func parseISO8601(_ raw: String) -> Date? {
        if let date = try? fractionalISOStyle.parse(raw) {
            return date
        }
        return try? standardISOStyle.parse(raw)
    }

    public static func makeEncoder(prettyPrinted: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = parseISO8601(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析 ISO-8601 日期字符串: \(raw)"
            )
        }
        return decoder
    }
}
