import DogWalkCore
import Foundation
import ImageIO
import OSLog
import SwiftData
import UIKit

// MARK: - SwiftData 持久化模型（全面满足 CloudKit 私有库同步要求：无 @Attribute(.unique)，全部非可选字段带默认值，由应用层 UUID 去重）

@Model
final class DogEntity {
    var id: UUID = UUID()
    var name: String = ""
    var breed: String = ""
    var birthday: Date?
    var energyLevelRaw: String = EnergyLevel.high.rawValue
    var customDailyGoalMinutes: Int?
    var customPuppyCapMinutes: Int?
    @Attribute(.externalStorage) var avatarData: Data?
    var createdAt: Date = Date()

    init(
        id: UUID = UUID(),
        name: String,
        breed: String = "",
        birthday: Date? = nil,
        energyLevel: EnergyLevel = .high,
        customDailyGoalMinutes: Int? = nil,
        customPuppyCapMinutes: Int? = nil,
        avatarData: Data? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.breed = breed
        self.birthday = birthday
        self.energyLevelRaw = energyLevel.rawValue
        self.customDailyGoalMinutes = customDailyGoalMinutes
        self.customPuppyCapMinutes = customPuppyCapMinutes
        self.avatarData = avatarData
        self.createdAt = createdAt
    }

    var energyLevel: EnergyLevel {
        get { EnergyLevel(rawValue: energyLevelRaw) ?? .high }
        set { energyLevelRaw = newValue.rawValue }
    }

    func toDTO(includeMedia: Bool = false) -> DogProfileDTO {
        DogProfileDTO(
            id: id,
            name: name,
            breed: breed,
            birthday: birthday,
            energyLevel: energyLevel,
            customDailyGoalMinutes: customDailyGoalMinutes,
            customPuppyCapMinutes: customPuppyCapMinutes,
            avatarDataBase64: includeMedia ? avatarData?.base64EncodedString() : nil
        )
    }
}

@Model
final class WalkerEntity {
    var id: UUID = UUID()
    var name: String = "我"
    var isMe: Bool = false
    var createdAt: Date = Date()

    init(id: UUID = UUID(), name: String, isMe: Bool = false, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.isMe = isMe
        self.createdAt = createdAt
    }

    func toDTO() -> WalkerDTO {
        WalkerDTO(id: id, name: name, isMe: isMe)
    }
}

@Model
final class WalkEntity {
    var id: UUID = UUID()
    var startDate: Date = Date()
    var endDate: Date = Date()
    var activeSeconds: Int = 0
    var distanceMeters: Double = 0
    var averageHeartRate: Double?
    var sourceRaw: String = WalkSource.phone.rawValue
    var walkerID: UUID?
    var walkerName: String = "我"
    var hkWorkoutID: UUID?
    var dogIDs: [UUID] = []
    var tripID: UUID?
    var placeName: String?
    var placeEdited: Bool?
    var displayPlace: String? {
        if source == .phone || source == .watch || source == .collar {
            return WalkNaming.displayPlace(placeName, manual: placeEdited == true)
        }
        return placeName
    }
    var displayTitle: String { displayPlace ?? WalkNaming.fallback(startDate) }
    var cityName: String?
    var note: String?
    var photoAssetIDs: [String] = []
    /// 冗余记录照片数量，供列表行判断而不触发 `inlinePhotoDatas` 外部存储 Blob 加载。
    var photoCount: Int = 0
    @Attribute(.externalStorage) var inlinePhotoDatas: [Data] = []
    @Attribute(.externalStorage) var encodedRouteData: Data = Data()
    var minLat: Double?
    var maxLat: Double?
    var minLon: Double?
    var maxLon: Double?
    @Attribute(.externalStorage) var dogRouteData: Data?
    var dogDistanceMeters: Double?
    var dogActivityJSON: Data?
    var collarSessionID: Int64?
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        activeSeconds: Int,
        distanceMeters: Double,
        averageHeartRate: Double? = nil,
        source: WalkSource,
        walkerID: UUID? = nil,
        walkerName: String = "我",
        hkWorkoutID: UUID? = nil,
        dogIDs: [UUID] = [],
        tripID: UUID? = nil,
        placeName: String? = nil,
        cityName: String? = nil,
        note: String? = nil,
        photoAssetIDs: [String] = [],
        inlinePhotoDatas: [Data] = [],
        points: [RoutePoint] = [],
        dogPoints: [RoutePoint]? = nil,
        dogDistanceMeters: Double? = nil,
        dogActivity: DogCollarActivityMetrics? = nil,
        collarSessionID: UInt32? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.activeSeconds = activeSeconds
        self.distanceMeters = distanceMeters
        self.averageHeartRate = averageHeartRate
        self.sourceRaw = source.rawValue
        self.walkerID = walkerID
        self.walkerName = walkerName
        self.hkWorkoutID = hkWorkoutID
        self.dogIDs = dogIDs
        self.tripID = tripID
        self.placeName = placeName
        self.cityName = cityName
        self.note = note
        self.photoAssetIDs = photoAssetIDs
        self.inlinePhotoDatas = inlinePhotoDatas
        self.photoCount = inlinePhotoDatas.count
        self.encodedRouteData = RouteCodec.encode(points)
        if let dogPoints, !dogPoints.isEmpty {
            self.dogRouteData = RouteCodec.encode(dogPoints)
        } else {
            self.dogRouteData = nil
        }
        self.dogDistanceMeters = dogDistanceMeters
        self.dogActivityJSON = dogActivity.flatMap { try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode($0) }
        self.collarSessionID = collarSessionID.map { Int64($0) }
        let combinedForBounds = points + (dogPoints ?? [])
        if let bounds = GeoMath.bounds(for: combinedForBounds) {
            self.minLat = bounds.minLat
            self.maxLat = bounds.maxLat
            self.minLon = bounds.minLon
            self.maxLon = bounds.maxLon
        }
        self.updatedAt = updatedAt
    }

    var source: WalkSource {
        get { WalkSource(rawValue: sourceRaw) ?? .phone }
        set { sourceRaw = newValue.rawValue }
    }

    var geoBounds: GeoBounds? {
        guard let minLat, let maxLat, let minLon, let maxLon else { return nil }
        return GeoBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }

    var hasRoute: Bool {
        minLat != nil && maxLat != nil
    }

    var routePoints: [RoutePoint] {
        RouteCodec.decode(encodedRouteData)
    }

    var dogRoutePoints: [RoutePoint] {
        guard let dogRouteData, !dogRouteData.isEmpty else { return [] }
        return RouteCodec.decode(dogRouteData)
    }

    /// Keep local previews consistent across the timeline, detail and analytics.
    func activitySummary() -> WalkRecordDTO {
        var summary = toSummaryDTO()
        if let preview = collarReplay()?.toActivityMetrics() {
            summary.dogActivity = preview
            summary.dogDistanceMeters = preview.fusedDistanceMeters
        }
        return summary
    }

    // Local preview only. No writes to SwiftData, exports, CloudKit or HealthKit.
    func collarReplay() -> CollarSessionPayload? {
        #if DEBUG
        guard let sid = collarSessionIDValue, dogActivity?.motionRevision == nil else { return nil }
        let url = URL.cachesDirectory.appendingPathComponent("collar-replay-\(sid).dwck")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 42 + 16 * 28800,
              let data = try? Data(contentsOf: url),
              let replay = try? CollarSessionPayload.decode(data),
              replay.matchesReplay(sessionID: sid, start: startDate, end: endDate) else { return nil }
        return replay
        #else
        return nil
        #endif
    }

    // Old records stored only the correction count, not the leash length.
    // A new preference must never pull a free-roaming walk toward its owner.
    func dogMapRoute(legacyLeash: Double) -> (points: [RoutePoint], adjusted: Int) {
        let metrics = dogActivity
        let count = metrics?.leashCorrections ?? 0
        let leash = metrics?.leashMeters ?? (count > 0 ? legacyLeash : 0)
        let owner = routePoints
        let route: (points: [RoutePoint], adjusted: Int)
        if let replay = collarReplay() {
            route = replay.correctedRoute(owner: owner, ownerStart: startDate, leash: leash)
        } else if metrics?.leashMeters == nil && count > 0 && (1...15).contains(leash) {
            route = CollarRoute.constrained(dogRoutePoints, owner: owner, leash: leash)
        } else {
            route = (dogRoutePoints, count)
        }
        return (CollarRoute.displayPoints(route.points, owner: owner, leash: leash), route.adjusted)
    }

    var hasDogRoute: Bool {
        guard let dogRouteData, !dogRouteData.isEmpty else { return false }
        return !dogRoutePoints.isEmpty
    }

    var dogActivity: DogCollarActivityMetrics? {
        get {
            guard let dogActivityJSON, !dogActivityJSON.isEmpty else { return nil }
            return try? DogWalkJSON.makeDecoder().decode(DogCollarActivityMetrics.self, from: dogActivityJSON)
        }
        set {
            if let newValue {
                dogActivityJSON = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(newValue)
            } else {
                dogActivityJSON = nil
            }
        }
    }

    var collarSessionIDValue: UInt32? {
        get { collarSessionID.flatMap { UInt32(exactly: $0) } }
        set { collarSessionID = newValue.map { Int64($0) } }
    }

    func updateRoute(_ points: [RoutePoint]) {
        encodedRouteData = RouteCodec.encode(points)
        let combined = points + dogRoutePoints
        if let bounds = GeoMath.bounds(for: combined) {
            minLat = bounds.minLat
            maxLat = bounds.maxLat
            minLon = bounds.minLon
            maxLon = bounds.maxLon
        } else {
            minLat = nil
            maxLat = nil
            minLon = nil
            maxLon = nil
        }
    }

    func updateDogRoute(_ points: [RoutePoint]) {
        if points.isEmpty {
            dogRouteData = nil
        } else {
            dogRouteData = RouteCodec.encode(points)
        }
        let combined = routePoints + points
        if let bounds = GeoMath.bounds(for: combined) {
            minLat = bounds.minLat
            maxLat = bounds.maxLat
            minLon = bounds.minLon
            maxLon = bounds.maxLon
        } else {
            minLat = nil
            maxLat = nil
            minLon = nil
            maxLon = nil
        }
    }

    /// 移除本次记录误绑或异常归并的项圈轨迹与狗狗活动数据，完整保留主人路线与其他记录字段。
    func clearCollarData() {
        dogRouteData = nil
        dogDistanceMeters = nil
        dogActivityJSON = nil
        collarSessionID = nil
        if let bounds = GeoMath.bounds(for: routePoints) {
            minLat = bounds.minLat
            maxLat = bounds.maxLat
            minLon = bounds.minLon
            maxLon = bounds.maxLon
        } else {
            minLat = nil
            maxLat = nil
            minLon = nil
            maxLon = nil
        }
        updatedAt = .now
    }

    func appendInlinePhoto(_ jpegData: Data, assetID: String?) {
        if let assetID, !photoAssetIDs.contains(assetID) {
            photoAssetIDs.append(assetID)
        }
        inlinePhotoDatas.append(jpegData)
        photoCount = inlinePhotoDatas.count
    }

    func removeInlinePhoto(at index: Int) {
        guard inlinePhotoDatas.indices.contains(index) else { return }
        inlinePhotoDatas.remove(at: index)
        if photoAssetIDs.indices.contains(index) {
            photoAssetIDs.remove(at: index)
        }
        photoCount = inlinePhotoDatas.count
    }

    /// 轻量摘要 DTO：不解码 `encodedRouteData` / `dogRouteData` 也不读取照片 Blob，专供首页、统计与足迹聚类使用。
    func toSummaryDTO(events: [WalkEventDTO] = []) -> WalkRecordDTO {
        WalkRecordDTO(
            id: id,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: activeSeconds,
            distanceMeters: distanceMeters,
            averageHeartRate: averageHeartRate,
            source: source,
            walkerID: walkerID,
            walkerName: walkerName,
            hkWorkoutID: hkWorkoutID,
            dogIDs: dogIDs,
            tripID: tripID,
            placeName: displayPlace, placeEdited: placeEdited,
            cityName: cityName,
            note: note,
            events: events,
            points: [],
            bounds: geoBounds,
            updatedAt: updatedAt,
            dogPoints: nil,
            dogDistanceMeters: dogDistanceMeters,
            dogActivity: dogActivity,
            collarSessionID: collarSessionIDValue
        )
    }

    func toDTO(events: [WalkEventDTO] = [], includeMedia: Bool = false, photoDatas: [Data]? = nil) -> WalkRecordDTO {
        let resolvedPhotos = photoDatas ?? inlinePhotoDatas
        let dogPts = dogRoutePoints
        return WalkRecordDTO(
            id: id,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: activeSeconds,
            distanceMeters: distanceMeters,
            averageHeartRate: averageHeartRate,
            source: source,
            walkerID: walkerID,
            walkerName: walkerName,
            hkWorkoutID: hkWorkoutID,
            dogIDs: dogIDs,
            tripID: tripID,
            placeName: placeName, placeEdited: placeEdited,
            cityName: cityName,
            note: note,
            events: events,
            points: routePoints,
            bounds: geoBounds,
            photoAssetIDs: includeMedia && !photoAssetIDs.isEmpty ? photoAssetIDs : nil,
            inlinePhotosBase64: includeMedia && !resolvedPhotos.isEmpty ? resolvedPhotos.map { $0.base64EncodedString() } : nil,
            updatedAt: updatedAt,
            dogPoints: dogPts.isEmpty ? nil : dogPts,
            dogDistanceMeters: dogDistanceMeters,
            dogActivity: dogActivity,
            collarSessionID: collarSessionIDValue
        )
    }
}

@Model
final class WalkEventEntity {
    var id: UUID = UUID()
    /// 可空：遛狗中打点关联 walkID；在家/阳台随手记或快捷指令独立打点为空。
    var walkID: UUID?
    var typeRaw: String = WalkEventType.note.rawValue
    var timestamp: Date = Date()
    var latitude: Double?
    var longitude: Double?
    var stoolScore: Int?
    var dogID: UUID?
    var socialItemID: UUID?
    var reactionRaw: String?
    var note: String?

    init(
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
        self.typeRaw = type.rawValue
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.stoolScore = stoolScore
        self.dogID = dogID
        self.socialItemID = socialItemID
        self.reactionRaw = reaction?.rawValue
        self.note = note
    }

    var type: WalkEventType {
        get { WalkEventType(rawValue: typeRaw) ?? .note }
        set { typeRaw = newValue.rawValue }
    }

    var reaction: SocialReaction? {
        get { reactionRaw.flatMap { SocialReaction(rawValue: $0) } }
        set { reactionRaw = newValue?.rawValue }
    }

    func toDTO() -> WalkEventDTO {
        WalkEventDTO(
            id: id,
            walkID: walkID,
            type: type,
            timestamp: timestamp,
            latitude: latitude,
            longitude: longitude,
            stoolScore: stoolScore,
            dogID: dogID,
            socialItemID: socialItemID,
            reaction: reaction,
            note: note
        )
    }
}

@Model
final class TripEntity {
    var id: UUID = UUID()
    var title: String = ""
    var startDate: Date = Date()
    var endDate: Date = Date()
    var city: String?
    var coverAssetID: String?
    var note: String?
    var walkIDs: [UUID] = []
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        title: String,
        startDate: Date,
        endDate: Date,
        city: String? = nil,
        coverAssetID: String? = nil,
        note: String? = nil,
        walkIDs: [UUID] = [],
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
        self.updatedAt = updatedAt
    }

    func toDTO(entries: [TripEntryDTO] = []) -> TripDTO {
        TripDTO(
            id: id,
            title: title,
            startDate: startDate,
            endDate: endDate,
            city: city,
            coverAssetID: coverAssetID,
            note: note,
            walkIDs: walkIDs,
            entries: entries,
            updatedAt: updatedAt
        )
    }
}

@Model
final class TripEntryEntity {
    var id: UUID = UUID()
    var tripID: UUID = UUID()
    var day: Date = Date()
    var text: String = ""
    var photoAssetIDs: [String] = []
    /// 降采样后的本地压缩图（PhotosPicker 选中后无须完整相册权限即可展示与备份）。
    @Attribute(.externalStorage) var inlinePhotoDatas: [Data] = []

    init(
        id: UUID = UUID(),
        tripID: UUID,
        day: Date = .now,
        text: String = "",
        photoAssetIDs: [String] = [],
        inlinePhotoDatas: [Data] = []
    ) {
        self.id = id
        self.tripID = tripID
        self.day = day
        self.text = text
        self.photoAssetIDs = photoAssetIDs
        self.inlinePhotoDatas = inlinePhotoDatas
    }

    func toDTO(includeMedia: Bool = false, photoDatas: [Data]? = nil) -> TripEntryDTO {
        let resolvedPhotos = photoDatas ?? inlinePhotoDatas
        return TripEntryDTO(
            id: id,
            day: day,
            text: text,
            photoAssetIDs: photoAssetIDs,
            inlinePhotosBase64: includeMedia && !resolvedPhotos.isEmpty ? resolvedPhotos.map { $0.base64EncodedString() } : nil
        )
    }
}

/// 独立单张照片实体（单条单 `Data` Blob，真正启用 SwiftData `@Attribute(.externalStorage)` 与 CloudKit `CKAsset`）：
/// 彻底消除 `[Data]` 嵌套数组被内联进 SQLite 并在序列化/反序列化时产生 10× 内存峰值的问题，同时支持按单张流式备份与恢复。
@Model
final class MediaPhotoEntity {
    static let walkOwnerKind = "walk"
    static let tripEntryOwnerKind = "tripEntry"

    var id: UUID = UUID()
    var ownerKind: String = MediaPhotoEntity.walkOwnerKind
    var ownerID: UUID = UUID()
    var sortOrder: Int = 0
    var assetID: String?
    @Attribute(.externalStorage) var imageData: Data = Data()
    var createdAt: Date = Date()

    init(
        id: UUID = UUID(),
        ownerKind: String,
        ownerID: UUID,
        sortOrder: Int = 0,
        assetID: String? = nil,
        imageData: Data,
        createdAt: Date = .now
    ) {
        self.id = id
        self.ownerKind = ownerKind
        self.ownerID = ownerID
        self.sortOrder = sortOrder
        self.assetID = assetID
        self.imageData = imageData
        self.createdAt = createdAt
    }
}

enum MediaPhotoStore {
    static func photos(ownerKind: String, ownerID: UUID, in context: ModelContext) -> [MediaPhotoEntity] {
        let all = (try? context.fetch(FetchDescriptor<MediaPhotoEntity>())) ?? []
        return all
            .filter { $0.ownerKind == ownerKind && $0.ownerID == ownerID }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.createdAt < rhs.createdAt
            }
    }

    static func firstPhotoData(ownerKind: String, ownerID: UUID, in context: ModelContext) -> Data? {
        photos(ownerKind: ownerKind, ownerID: ownerID, in: context).first?.imageData
    }

    static func deletePhotos(ownerKind: String, ownerID: UUID, in context: ModelContext) {
        for photo in photos(ownerKind: ownerKind, ownerID: ownerID, in: context) {
            context.delete(photo)
        }
    }

    /// 兼容存量升级：将旧版本写在 `WalkEntity.inlinePhotoDatas` / `TripEntryEntity.inlinePhotoDatas` 里的 `[Data]` 迁移至独立单 Blob `MediaPhotoEntity` 并清空旧数组。
    @discardableResult
    static func migrateLegacyInlinePhotosIfNeeded(context: ModelContext) -> Int {
        var migrated = 0
        if let walks = try? context.fetch(FetchDescriptor<WalkEntity>()) {
            for walk in walks {
                let legacy = walk.inlinePhotoDatas
                if !legacy.isEmpty {
                    let existing = photos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context)
                    var nextOrder = (existing.map(\.sortOrder).max() ?? -1) + 1
                    for (idx, data) in legacy.enumerated() {
                        let assetID = walk.photoAssetIDs.indices.contains(idx) ? walk.photoAssetIDs[idx] : nil
                        context.insert(MediaPhotoEntity(
                            ownerKind: MediaPhotoEntity.walkOwnerKind,
                            ownerID: walk.id,
                            sortOrder: nextOrder,
                            assetID: assetID,
                            imageData: data
                        ))
                        nextOrder += 1
                        migrated += 1
                    }
                    walk.inlinePhotoDatas = []
                    walk.photoCount = existing.count + legacy.count
                } else {
                    let count = photos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context).count
                    if walk.photoCount != count {
                        walk.photoCount = count
                    }
                }
            }
        }

        if let entries = try? context.fetch(FetchDescriptor<TripEntryEntity>()) {
            for entry in entries {
                let legacy = entry.inlinePhotoDatas
                guard !legacy.isEmpty else { continue }
                let existing = photos(ownerKind: MediaPhotoEntity.tripEntryOwnerKind, ownerID: entry.id, in: context)
                var nextOrder = (existing.map(\.sortOrder).max() ?? -1) + 1
                for (idx, data) in legacy.enumerated() {
                    let assetID = entry.photoAssetIDs.indices.contains(idx) ? entry.photoAssetIDs[idx] : nil
                    context.insert(MediaPhotoEntity(
                        ownerKind: MediaPhotoEntity.tripEntryOwnerKind,
                        ownerID: entry.id,
                        sortOrder: nextOrder,
                        assetID: assetID,
                        imageData: data
                    ))
                    nextOrder += 1
                    migrated += 1
                }
                entry.inlinePhotoDatas = []
            }
        }

        if migrated > 0 {
            _ = PersistenceHelper.save(context, source: "MediaPhotoStore.migrateLegacyInlinePhotosIfNeeded")
        }
        return migrated
    }
}

@Model
final class WeightEntryEntity {
    var id: UUID = UUID()
    var dogID: UUID = UUID()
    var date: Date = Date()
    var kg: Double = 0
    var note: String?

    init(id: UUID = UUID(), dogID: UUID, date: Date = .now, kg: Double, note: String? = nil) {
        self.id = id
        self.dogID = dogID
        self.date = date
        self.kg = kg
        self.note = note
    }

    func toDTO() -> WeightEntryDTO {
        WeightEntryDTO(id: id, dogID: dogID, date: date, kg: kg, note: note)
    }
}

@Model
final class SocialItemEntity {
    var id: UUID = UUID()
    var category: String = ""
    var title: String = ""
    var builtin: Bool = true
    var sortOrder: Int = 0

    init(id: UUID = UUID(), category: String, title: String, builtin: Bool = true, sortOrder: Int = 0) {
        self.id = id
        self.category = category
        self.title = title
        self.builtin = builtin
        self.sortOrder = sortOrder
    }

    func toDTO() -> SocialItemDTO {
        SocialItemDTO(id: id, category: category, title: title, builtin: builtin)
    }
}

@Model
final class SocialExposureEntity {
    var id: UUID = UUID()
    var dogID: UUID = UUID()
    var itemID: UUID = UUID()
    var date: Date = Date()
    var reactionRaw: String = SocialReaction.pending.rawValue
    var walkID: UUID?
    var note: String?

    init(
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
        self.reactionRaw = reaction.rawValue
        self.walkID = walkID
        self.note = note
    }

    var reaction: SocialReaction {
        get { SocialReaction(rawValue: reactionRaw) ?? .pending }
        set { reactionRaw = newValue.rawValue }
    }

    func toDTO() -> SocialExposureDTO {
        SocialExposureDTO(
            id: id,
            dogID: dogID,
            itemID: itemID,
            date: date,
            reaction: reaction,
            walkID: walkID,
            note: note
        )
    }
}

// MARK: - 本机专属 Apple 健康（HealthKit）隔离模型（严禁同步至 iCloud / CloudKit，严格遵守 App Store Guideline 5.1.3(i)）

/// 存放所有散步记录关联的人端平均心率与 Apple 健康体能训练 UUID；仅落盘于本机 `DogWalkLocalHealth.store`（`cloudKitDatabase: .none` + 排除系统云备份）。
@Model
final class LocalHealthLinkEntity {
    var id: UUID = UUID()
    var walkID: UUID = UUID()
    var hkWorkoutID: UUID?
    var stepCount: Int?
    var estimatedDistance: Bool?
    var recordedHere: Bool?
    var helperAttempted: Bool?
    var energyIncomplete: Bool?
    var allowsTimeLookup: Bool { recordedHere == true || (recordedHere == nil && helperFixes != nil) }
    var helperFixes: Int?
    var fusedFixes: Int?
    var watchPulseCount: Int?
    var healthSampleCount: Int?
    var pulseFromWorkout: Bool?
    var pulsePauses: Data?
    var averageHeartRate: Double?
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        walkID: UUID,
        hkWorkoutID: UUID? = nil,
        averageHeartRate: Double? = nil,
        stepCount: Int? = nil,
        estimatedDistance: Bool? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.walkID = walkID
        self.hkWorkoutID = hkWorkoutID
        self.stepCount = stepCount
        self.estimatedDistance = estimatedDistance
        self.averageHeartRate = averageHeartRate
        self.updatedAt = updatedAt
    }
}

/// 从 Apple 健康（HealthKit）补录的历史步行/训练记录；完整隔离在本机专属存储区 `DogWalkLocalHealth.store`，永不进入 CloudKit 同步库。
@Model
final class LocalHealthWalkEntity {
    var id: UUID = UUID()
    var startDate: Date = Date()
    var endDate: Date = Date()
    var activeSeconds: Int = 0
    var distanceMeters: Double = 0
    var averageHeartRate: Double?
    var stepCount: Int?
    var estimatedDistance: Bool?
    var walkerID: UUID?
    var walkerName: String = "我"
    var hkWorkoutID: UUID?
    var dogIDs: [UUID] = []
    var placeName: String?
    var cityName: String?
    var note: String?
    @Attribute(.externalStorage) var encodedRouteData: Data = Data()
    var minLat: Double?
    var maxLat: Double?
    var minLon: Double?
    var maxLon: Double?
    var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        activeSeconds: Int,
        distanceMeters: Double,
        averageHeartRate: Double? = nil,
        walkerID: UUID? = nil,
        walkerName: String = "我",
        hkWorkoutID: UUID? = nil,
        dogIDs: [UUID] = [],
        placeName: String? = nil,
        cityName: String? = nil,
        note: String? = nil,
        points: [RoutePoint] = [],
        updatedAt: Date = .now
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.activeSeconds = activeSeconds
        self.distanceMeters = distanceMeters
        self.averageHeartRate = averageHeartRate
        self.walkerID = walkerID
        self.walkerName = walkerName
        self.hkWorkoutID = hkWorkoutID
        self.dogIDs = dogIDs
        self.placeName = placeName
        self.cityName = cityName
        self.note = note
        self.encodedRouteData = RouteCodec.encode(points)
        if let bounds = GeoMath.bounds(for: points) {
            self.minLat = bounds.minLat
            self.maxLat = bounds.maxLat
            self.minLon = bounds.minLon
            self.maxLon = bounds.maxLon
        }
        self.updatedAt = updatedAt
    }

    var geoBounds: GeoBounds? {
        guard let minLat, let maxLat, let minLon, let maxLon else { return nil }
        return GeoBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }

    var hasRoute: Bool {
        minLat != nil && maxLat != nil
    }

    var routePoints: [RoutePoint] {
        RouteCodec.decode(encodedRouteData)
    }

    func participantNames(in dogs: [DogEntity]) -> String {
        guard !dogIDs.isEmpty else { return "未指定" }
        var names = dogs.filter { dogIDs.contains($0.id) }.map(\.name)
        if names.count < dogIDs.count { names.append("历史档案") }
        return names.joined(separator: "、")
    }

    func toSummaryDTO(events: [WalkEventDTO] = []) -> WalkRecordDTO {
        WalkRecordDTO(
            id: id,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: activeSeconds,
            distanceMeters: distanceMeters,
            stepCount: stepCount, estimatedDistance: estimatedDistance,
            averageHeartRate: averageHeartRate,
            source: .healthKit,
            walkerID: walkerID,
            walkerName: walkerName,
            hkWorkoutID: hkWorkoutID,
            dogIDs: dogIDs,
            placeName: placeName,
            cityName: cityName,
            note: note,
            events: events,
            points: [],
            bounds: geoBounds,
            updatedAt: updatedAt
        )
    }

    func toDTO(events: [WalkEventDTO] = []) -> WalkRecordDTO {
        WalkRecordDTO(
            id: id,
            startDate: startDate,
            endDate: endDate,
            activeSeconds: activeSeconds,
            distanceMeters: distanceMeters,
            stepCount: stepCount, estimatedDistance: estimatedDistance,
            averageHeartRate: averageHeartRate,
            source: .healthKit,
            walkerID: walkerID,
            walkerName: walkerName,
            hkWorkoutID: hkWorkoutID,
            dogIDs: dogIDs,
            placeName: placeName,
            cityName: cityName,
            note: note,
            events: events,
            points: routePoints,
            bounds: geoBounds,
            updatedAt: updatedAt
        )
    }
}

/// 强制守护 HealthKit 与 CloudKit 隔离边界：确保任何 HealthKit 读取的心率、训练 UUID 与历史补录记录只驻留在本机专属存储区。
enum WatchAssignment {
    static func assign(_ walk: WalkEntity, to dog: DogEntity, in context: ModelContext) throws {
        guard walk.source == .watch, walk.dogIDs.isEmpty else { return }
        let id = walk.id
        let events = try context.fetch(FetchDescriptor<WalkEventEntity>()).filter { $0.walkID == id }
        let exposures = try context.fetch(FetchDescriptor<SocialExposureEntity>()).filter { $0.walkID == id }
        walk.dogIDs = [dog.id]
        walk.updatedAt = .now
        for exposure in exposures { exposure.dogID = dog.id }
        for event in events {
            event.dogID = dog.id
            if event.type == .social, let item = event.socialItemID,
               !exposures.contains(where: { $0.id == event.id || ($0.itemID == item && $0.date == event.timestamp) }) {
                context.insert(SocialExposureEntity(id: event.id, dogID: dog.id, itemID: item,
                    date: event.timestamp, reaction: event.reaction ?? .pending, walkID: id, note: event.note))
            }
        }
        try context.save()
    }
}

enum LocalHealthBoundary {
    static func upsertLink(
        walkID: UUID,
        hkWorkoutID: UUID? = nil,
        averageHeartRate: Double? = nil,
        stepCount: Int? = nil,
        estimatedDistance: Bool? = nil,
        recordedHere: Bool? = nil, helperAttempted: Bool? = nil,
        helperFixes: Int? = nil, fusedFixes: Int? = nil,
        watchPulseCount: Int? = nil, pauses: [DateInterval]? = nil,
        in context: ModelContext
    ) {
        guard hkWorkoutID != nil || averageHeartRate != nil || stepCount != nil || estimatedDistance == true || helperFixes != nil || recordedHere == true else { return }
        let links = (try? context.fetch(FetchDescriptor<LocalHealthLinkEntity>())) ?? []
        let link: LocalHealthLinkEntity
        if let existing = links.first(where: { $0.walkID == walkID }) {
            link = existing
            if let hkWorkoutID { existing.hkWorkoutID = hkWorkoutID }
            if let averageHeartRate { existing.averageHeartRate = averageHeartRate }
            if let stepCount { existing.stepCount = stepCount }
            if let estimatedDistance { existing.estimatedDistance = estimatedDistance }
            existing.updatedAt = .now
        } else {
            link = LocalHealthLinkEntity(
                walkID: walkID,
                hkWorkoutID: hkWorkoutID,
                averageHeartRate: averageHeartRate,
                stepCount: stepCount, estimatedDistance: estimatedDistance
            )
            context.insert(link)
        }
        if let recordedHere { link.recordedHere = recordedHere }
        if let helperAttempted { link.helperAttempted = helperAttempted }
        if let helperFixes { link.helperFixes = helperFixes }
        if let fusedFixes { link.fusedFixes = fusedFixes }
        if let watchPulseCount { link.watchPulseCount = watchPulseCount }
        if let pauses { link.pulsePauses = try? JSONEncoder().encode(pauses) }
    }

    static func link(for walkID: UUID, in context: ModelContext) -> LocalHealthLinkEntity? {
        let links = (try? context.fetch(FetchDescriptor<LocalHealthLinkEntity>())) ?? []
        return links.first { $0.walkID == walkID }
    }

    static func linksByWalkID(in context: ModelContext) -> [UUID: LocalHealthLinkEntity] {
        let links = (try? context.fetch(FetchDescriptor<LocalHealthLinkEntity>())) ?? []
        return Dictionary(links.map { ($0.walkID, $0) }, uniquingKeysWith: { first, second in
            first.updatedAt >= second.updatedAt ? first : second
        })
    }

    static func deleteLink(for walkID: UUID, in context: ModelContext) {
        guard let links = try? context.fetch(FetchDescriptor<LocalHealthLinkEntity>()) else { return }
        for link in links where link.walkID == walkID {
            context.delete(link)
        }
    }

    /// 已有用户升级迁移与持续自检：把曾写在 `WalkEntity` 上的心率/训练标识及 `.healthKit` 来源记录自动迁出 CloudKit 同步库至本机专属库。
    @discardableResult
    static func migrateAndEnforce(context: ModelContext) -> Int {
        guard let walks = try? context.fetch(FetchDescriptor<WalkEntity>()) else { return 0 }
        let existingLocalWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>())) ?? []
        var existingLocalWalkIDs = Set(existingLocalWalks.map(\.id))
        var touched = 0

        for walk in walks {
            if walk.source == .healthKit {
                if !existingLocalWalkIDs.contains(walk.id) {
                    let local = LocalHealthWalkEntity(
                        id: walk.id,
                        startDate: walk.startDate,
                        endDate: walk.endDate,
                        activeSeconds: walk.activeSeconds,
                        distanceMeters: walk.distanceMeters,
                        averageHeartRate: walk.averageHeartRate,
                        walkerID: walk.walkerID,
                        walkerName: walk.walkerName,
                        hkWorkoutID: walk.hkWorkoutID,
                        dogIDs: walk.dogIDs,
                        placeName: walk.placeName,
                        cityName: walk.cityName,
                        note: walk.note,
                        points: walk.routePoints,
                        updatedAt: walk.updatedAt
                    )
                    context.insert(local)
                    existingLocalWalkIDs.insert(walk.id)
                }
                context.delete(walk)
                touched += 1
            } else if walk.averageHeartRate != nil || walk.hkWorkoutID != nil {
                upsertLink(
                    walkID: walk.id,
                    hkWorkoutID: walk.hkWorkoutID,
                    averageHeartRate: walk.averageHeartRate,
                    in: context
                )
                walk.averageHeartRate = nil
                walk.hkWorkoutID = nil
                walk.updatedAt = .now
                touched += 1
            }
        }

        if touched > 0 {
            _ = PersistenceHelper.save(context, source: "LocalHealthBoundary.migrateAndEnforce")
        }
        return touched
    }
}

// MARK: - 持久化工具与图像降采样

enum PersistenceHelper {
    static let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "Persistence")

    @discardableResult
    static func save(_ context: ModelContext, source: String = #function) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            logger.error("SwiftData save failed in \(source, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// 后台 ImageIO 降采样工具：将原图压缩到合理分辨率与体积，杜绝 12MP–48MP 原图塞爆 SwiftData 和内存。
enum ImageDownsampler {
    static func downsampleJPEG(data: Data, maxPixelSize: CGFloat, quality: CGFloat = 0.78) -> Data? {
        let cfData = data as CFData
        guard let source = CGImageSourceCreateWithData(cfData, nil) else {
            return UIImage(data: data)?.jpegData(compressionQuality: quality)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)?.jpegData(compressionQuality: quality)
        }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
    }
}

// MARK: - CloudKit 跨设备合并去重器（弥补 CloudKit 不支持数据库唯一约束）

enum CloudSyncDeduplicator {
    @MainActor
    @discardableResult
    static func deduplicateIfNeeded(context: ModelContext) -> Int {
        var removed = 0

        if let dogs = (try? context.fetch(FetchDescriptor<DogEntity>()))?.sorted(by: { $0.createdAt < $1.createdAt }) {
            var seen: Set<UUID> = []
            for d in dogs {
                if !seen.insert(d.id).inserted {
                    context.delete(d)
                    removed += 1
                }
            }
        }

        if let walkers = (try? context.fetch(FetchDescriptor<WalkerEntity>()))?.sorted(by: { $0.createdAt < $1.createdAt }) {
            var seenIDs: Set<UUID> = []
            var keptPrimaryMe = false
            for w in walkers {
                if !seenIDs.insert(w.id).inserted {
                    context.delete(w)
                    removed += 1
                    continue
                }
                if w.isMe && w.name == "我" {
                    if keptPrimaryMe {
                        context.delete(w)
                        removed += 1
                    } else {
                        keptPrimaryMe = true
                    }
                }
            }
        }

        if let walks = (try? context.fetch(FetchDescriptor<WalkEntity>()))?.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            var seen: Set<UUID> = []
            for w in walks {
                if !seen.insert(w.id).inserted {
                    context.delete(w)
                    removed += 1
                }
            }
        }

        if let events = (try? context.fetch(FetchDescriptor<WalkEventEntity>()))?.sorted(by: { $0.timestamp < $1.timestamp }) {
            var seen: Set<UUID> = []
            for ev in events {
                if !seen.insert(ev.id).inserted {
                    context.delete(ev)
                    removed += 1
                }
            }
        }

        if let trips = (try? context.fetch(FetchDescriptor<TripEntity>()))?.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            var seen: Set<UUID> = []
            for t in trips {
                if !seen.insert(t.id).inserted {
                    context.delete(t)
                    removed += 1
                }
            }
        }

        if let entries = (try? context.fetch(FetchDescriptor<TripEntryEntity>()))?.sorted(by: { $0.day < $1.day }) {
            var seen: Set<UUID> = []
            for e in entries {
                if !seen.insert(e.id).inserted {
                    context.delete(e)
                    removed += 1
                }
            }
        }

        if let weights = (try? context.fetch(FetchDescriptor<WeightEntryEntity>()))?.sorted(by: { $0.date < $1.date }) {
            var seen: Set<UUID> = []
            for w in weights {
                if !seen.insert(w.id).inserted {
                    context.delete(w)
                    removed += 1
                }
            }
        }

        if let items = (try? context.fetch(FetchDescriptor<SocialItemEntity>()))?.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            var seen: Set<UUID> = []
            for item in items {
                if !seen.insert(item.id).inserted {
                    context.delete(item)
                    removed += 1
                }
            }
        }

        if let exposures = (try? context.fetch(FetchDescriptor<SocialExposureEntity>()))?.sorted(by: { $0.date < $1.date }) {
            var seen: Set<UUID> = []
            for exp in exposures {
                if !seen.insert(exp.id).inserted {
                    context.delete(exp)
                    removed += 1
                }
            }
        }

        if let links = (try? context.fetch(FetchDescriptor<LocalHealthLinkEntity>()))?.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            var seenWalks: Set<UUID> = []
            for link in links {
                if !seenWalks.insert(link.walkID).inserted {
                    context.delete(link)
                    removed += 1
                }
            }
        }

        if let localWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>()))?.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            var seenIDs: Set<UUID> = []
            for lw in localWalks {
                if !seenIDs.insert(lw.id).inserted {
                    context.delete(lw)
                    removed += 1
                }
            }
        }

        if let photos = (try? context.fetch(FetchDescriptor<MediaPhotoEntity>()))?.sorted(by: { $0.createdAt < $1.createdAt }) {
            var seenIDs: Set<UUID> = []
            for p in photos {
                if !seenIDs.insert(p.id).inserted {
                    context.delete(p)
                    removed += 1
                }
            }
        }

        if removed > 0 {
            _ = PersistenceHelper.save(context, source: "CloudSyncDeduplicator")
        }
        return removed
    }
}

// MARK: - 进程级共享 SwiftData 双库容器（普通记录支持 iCloud CloudKit 私有同步；Apple 健康数据永久隔离在本机库）

enum DogWalkModelContainer {
    enum CloudSyncContainerMode: Equatable {
        case cloudKit(containerID: String)
        case localDisabledByUser
        case localDemoMemory
        case localFallback(String)
    }

    static let cloudSyncModels: [any PersistentModel.Type] = [
        DogEntity.self,
        WalkerEntity.self,
        WalkEntity.self,
        WalkEventEntity.self,
        TripEntity.self,
        TripEntryEntity.self,
        MediaPhotoEntity.self,
        WeightEntryEntity.self,
        SocialItemEntity.self,
        SocialExposureEntity.self
    ]

    static let localHealthModels: [any PersistentModel.Type] = [
        LocalHealthLinkEntity.self,
        LocalHealthWalkEntity.self
    ]

    static let cloudSyncSchema = Schema(cloudSyncModels)
    static let localHealthSchema = Schema(localHealthModels)
    static let schema = Schema(cloudSyncModels + localHealthModels)

    /// 商店截图演示隔离模式（仅 DEBUG 且显式传入 `--store-demo-fixtures` 时生效，绝不影响真实用户）。
    static var isStoreDemoMode: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--store-demo-fixtures")
        #else
        return false
        #endif
    }

    @MainActor
    static private(set) var containerMode: CloudSyncContainerMode = .localDisabledByUser

    /// 进程级唯一共享容器：供 DogWalkApp、WalkSessionManager 与所有 App Intents 统一复用，杜绝多容器写锁与 @Query 不同步。
    @MainActor
    static let shared: ModelContainer = makeShared()

    private static func excludeFromBackup(_ storeURL: URL) {
        // SwiftData 可将较大的健康路线写到同级 .<库名>_SUPPORT/_EXTERNAL_DATA。
        // 首次保存前标记健康库自己的目录，让新建文件继承，保留原库和已有路线的位置。
        let supportURL = storeURL.deletingLastPathComponent()
            .appendingPathComponent(".\(storeURL.deletingPathExtension().lastPathComponent)_SUPPORT", isDirectory: true)
        let candidates = [
            storeURL,
            URL(fileURLWithPath: storeURL.path + "-wal"),
            URL(fileURLWithPath: storeURL.path + "-shm"),
            supportURL
        ]
        for var fileURL in candidates {
            do {
                if fileURL == supportURL {
                    try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
                } else if !FileManager.default.fileExists(atPath: fileURL.path) {
                    continue
                }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try fileURL.setResourceValues(values)
            } catch {
                PersistenceHelper.logger.error("无法设置本机健康库的备份排除标记。")
            }
        }
    }

    @MainActor
    static func makeShared() -> ModelContainer {
        // 1. 商店素材演示模式：独立内存库，零读写磁盘、零 CloudKit 交互
        if isStoreDemoMode {
            let demoConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            do {
                containerMode = .localDemoMemory
                return try ModelContainer(for: schema, configurations: [demoConfig])
            } catch {
                fatalError("无法初始化演示内存数据库：\(error)")
            }
        }

        let wantCloud = AppSettingsStore.shared.iCloudSyncEnabled

        // 2. 优先使用 App Group 共享目录：普通记录走 CloudKit（或本机），Apple 健康数据永久走独立本机库（cloudKitDatabase: .none）
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DogWalkSchema.appGroupID) {
            let storeURL = groupURL.appendingPathComponent("DogWalk.store")
            let localHealthURL = groupURL.appendingPathComponent("DogWalkLocalHealth.store")
            let localHealthConfig = ModelConfiguration(
                "DogWalkLocalHealth",
                schema: localHealthSchema,
                url: localHealthURL,
                cloudKitDatabase: .none
            )

            if wantCloud {
                let cloudConfig = ModelConfiguration(
                    "DogWalkCloud",
                    schema: cloudSyncSchema,
                    url: storeURL,
                    cloudKitDatabase: .private(DogWalkSchema.iCloudContainerID)
                )
                do {
                    let container = try ModelContainer(for: schema, configurations: [cloudConfig, localHealthConfig])
                    excludeFromBackup(localHealthURL)
                    containerMode = .cloudKit(containerID: DogWalkSchema.iCloudContainerID)
                    return container
                } catch {
                    PersistenceHelper.logger.error("CloudKit 容器初始化失败，已降级到本机共享库：\(error.localizedDescription, privacy: .public)")
                    containerMode = .localFallback(error.localizedDescription)
                }
            } else {
                containerMode = .localDisabledByUser
            }

            let localConfig = ModelConfiguration(
                "DogWalkCloud",
                schema: cloudSyncSchema,
                url: storeURL,
                cloudKitDatabase: .none
            )
            do {
                let container = try ModelContainer(for: schema, configurations: [localConfig, localHealthConfig])
                excludeFromBackup(localHealthURL)
                return container
            } catch {
                PersistenceHelper.logger.fault("打开 App Group 数据库失败（\(storeURL.path, privacy: .public)）：\(error.localizedDescription, privacy: .public)")
                if FileManager.default.fileExists(atPath: storeURL.path) {
                    fatalError("无法打开现有共享数据库（为防止数据分裂已阻止回退至空库）：\(error)")
                }
            }
        }

        // 3. 极端兜底：无 App Group 时的沙盒本机双库
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let fallbackMainURL = appSupport.appendingPathComponent("DogWalkFallback.store")
        let fallbackHealthURL = appSupport.appendingPathComponent("DogWalkLocalHealth.store")
        let fallbackMain = ModelConfiguration("DogWalkCloud", schema: cloudSyncSchema, url: fallbackMainURL, cloudKitDatabase: .none)
        let fallbackHealth = ModelConfiguration("DogWalkLocalHealth", schema: localHealthSchema, url: fallbackHealthURL, cloudKitDatabase: .none)
        do {
            if containerMode == .localDisabledByUser && wantCloud {
                containerMode = .localFallback("未检测到共享容器")
            }
            let container = try ModelContainer(for: schema, configurations: [fallbackMain, fallbackHealth])
            excludeFromBackup(fallbackHealthURL)
            return container
        } catch {
            fatalError("无法初始化 SwiftData 本地数据库：\(error)")
        }
    }

    @MainActor
    static func seedInitialDataIfNeeded(context: ModelContext) {
        let walkerDescriptor = FetchDescriptor<WalkerEntity>()
        if ((try? context.fetchCount(walkerDescriptor)) ?? 0) == 0 {
            context.insert(WalkerEntity(name: "我", isMe: true))
        }

        let socialDescriptor = FetchDescriptor<SocialItemEntity>()
        if ((try? context.fetchCount(socialDescriptor)) ?? 0) == 0 {
            for (idx, item) in SocializationCatalog.builtinItems.enumerated() {
                context.insert(SocialItemEntity(
                    id: item.id,
                    category: item.category,
                    title: item.title,
                    builtin: true,
                    sortOrder: idx
                ))
            }
        }

        PersistenceHelper.save(context)
        _ = MediaPhotoStore.migrateLegacyInlinePhotosIfNeeded(context: context)
        _ = LocalHealthBoundary.migrateAndEnforce(context: context)
        _ = CloudSyncDeduplicator.deduplicateIfNeeded(context: context)
    }
}
