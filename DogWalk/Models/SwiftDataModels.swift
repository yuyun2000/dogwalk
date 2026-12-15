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
        if let bounds = GeoMath.bounds(for: points) {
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

    func updateRoute(_ points: [RoutePoint]) {
        encodedRouteData = RouteCodec.encode(points)
        if let bounds = GeoMath.bounds(for: points) {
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

    /// 轻量摘要 DTO：不解码 `encodedRouteData` 也不读取照片 Blob，专供首页、统计与足迹聚类使用。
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
            placeName: placeName,
            cityName: cityName,
            note: note,
            events: events,
            points: [],
            bounds: geoBounds,
            updatedAt: updatedAt
        )
    }

    func toDTO(events: [WalkEventDTO] = [], includeMedia: Bool = false) -> WalkRecordDTO {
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
            placeName: placeName,
            cityName: cityName,
            note: note,
            events: events,
            points: routePoints,
            bounds: geoBounds,
            photoAssetIDs: includeMedia && !photoAssetIDs.isEmpty ? photoAssetIDs : nil,
            inlinePhotosBase64: includeMedia && !inlinePhotoDatas.isEmpty ? inlinePhotoDatas.map { $0.base64EncodedString() } : nil,
            updatedAt: updatedAt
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

    func toDTO(includeMedia: Bool = false) -> TripEntryDTO {
        TripEntryDTO(
            id: id,
            day: day,
            text: text,
            photoAssetIDs: photoAssetIDs,
            inlinePhotosBase64: includeMedia && !inlinePhotoDatas.isEmpty ? inlinePhotoDatas.map { $0.base64EncodedString() } : nil
        )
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

// MARK: - 持久化工具与图像降采样

enum PersistenceHelper {
    static let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "Persistence")

    @MainActor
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

        if removed > 0 {
            _ = PersistenceHelper.save(context, source: "CloudSyncDeduplicator")
        }
        return removed
    }
}

// MARK: - 进程级共享 SwiftData 容器（自动支持 iCloud CloudKit 私有同步 + 安全本地兜底）

enum DogWalkModelContainer {
    enum CloudSyncContainerMode: Equatable {
        case cloudKit(containerID: String)
        case localDisabledByUser
        case localDemoMemory
        case localFallback(String)
    }

    static let schema = Schema([
        DogEntity.self,
        WalkerEntity.self,
        WalkEntity.self,
        WalkEventEntity.self,
        TripEntity.self,
        TripEntryEntity.self,
        WeightEntryEntity.self,
        SocialItemEntity.self,
        SocialExposureEntity.self
    ])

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

        // 2. 优先使用 App Group 共享目录，并在开启 iCloud 时启用 CloudKit 私有库自动同步
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DogWalkSchema.appGroupID) {
            let storeURL = groupURL.appendingPathComponent("DogWalk.store")

            if wantCloud {
                let cloudConfig = ModelConfiguration(
                    schema: schema,
                    url: storeURL,
                    cloudKitDatabase: .private(DogWalkSchema.iCloudContainerID)
                )
                do {
                    let container = try ModelContainer(for: schema, configurations: [cloudConfig])
                    containerMode = .cloudKit(containerID: DogWalkSchema.iCloudContainerID)
                    return container
                } catch {
                    PersistenceHelper.logger.error("CloudKit 容器初始化失败，已降级到本机共享库：\(error.localizedDescription, privacy: .public)")
                    containerMode = .localFallback(error.localizedDescription)
                }
            } else {
                containerMode = .localDisabledByUser
            }

            let localConfig = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
            do {
                return try ModelContainer(for: schema, configurations: [localConfig])
            } catch {
                PersistenceHelper.logger.fault("打开 App Group 数据库失败（\(storeURL.path, privacy: .public)）：\(error.localizedDescription, privacy: .public)")
                if FileManager.default.fileExists(atPath: storeURL.path) {
                    fatalError("无法打开现有共享数据库（为防止数据分裂已阻止回退至空库）：\(error)")
                }
            }
        }

        // 3. 极端兜底：无 App Group 时的沙盒本机库
        let fallbackConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false, cloudKitDatabase: .none)
        do {
            if containerMode == .localDisabledByUser && wantCloud {
                containerMode = .localFallback("未检测到共享容器")
            }
            return try ModelContainer(for: schema, configurations: [fallbackConfig])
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

        // 同步存量 WalkEntity 的 photoCount（迁移兜底）
        if let walks = try? context.fetch(FetchDescriptor<WalkEntity>()) {
            for w in walks where w.photoCount == 0 && !w.inlinePhotoDatas.isEmpty {
                w.photoCount = w.inlinePhotoDatas.count
            }
        }

        PersistenceHelper.save(context)
        _ = CloudSyncDeduplicator.deduplicateIfNeeded(context: context)
    }
}
