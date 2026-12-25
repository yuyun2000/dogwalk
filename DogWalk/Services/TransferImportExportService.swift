import DogWalkCore
import Foundation
import SwiftData

/// 管理安全作用域 URL 生命周期的 RAII 句柄：供 v2 流式备份在预览→按需恢复期间直接从原文件流式读取媒体，
/// 既不提前把整包照片读入内存，也不在临时目录复制整份大文件；释放后自动归还安全作用域权限。
final class SecurityScopedArchiveAccess: @unchecked Sendable {
    let url: URL
    private let accessed: Bool
    private let lock = NSLock()
    private var released = false

    init(url: URL) {
        self.url = url
        self.accessed = url.startAccessingSecurityScopedResource()
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        guard accessed, !released else { return }
        url.stopAccessingSecurityScopedResource()
        released = true
    }

    deinit {
        release()
    }
}

struct BackupTransferProgress: Sendable, Equatable {
    let fraction: Double
    let stageText: String
}

struct ImportCommitOutcome: Sendable {
    let importedWalkIDs: [UUID]
    let cancelled: Bool
    var restoredHealthLinkCount = 0
}

struct ImportPreviewSummary: Identifiable, Sendable {
    let id = UUID()
    let sourceFilename: String
    let envelope: DogWalkTransferEnvelope
    let newWalkCount: Int
    let duplicateWalkCount: Int
    let recoverableHealthLinkIDs: Set<UUID>
    let archiveFormatVersion: Int
    let mediaEntryCount: Int
    let totalMediaBytes: UInt64
    let streamingArchiveAccess: SecurityScopedArchiveAccess?
    var gpxSettled: Bool?

    var isFullBackup: Bool {
        envelope.isBackupArchive
    }

    /// 仅当不是整库备份、且包含未归属狗狗的记录（如外部 GPX）时，提示默认指定狗狗。
    var needsDogAssignment: Bool {
        !isFullBackup && envelope.walks.contains { $0.dogIDs.isEmpty }
    }

    var formattedMediaSize: String? {
        guard totalMediaBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(min(totalMediaBytes, UInt64(Int64.max))), countStyle: .file)
    }
}

enum TransferImportExportService {
    /// 后台流式导出 v2 `.dogwalk` 离线备份（ZIP STORE 容器 + 单张 `MediaPhotoEntity` 逐张流式落盘）：
    /// - 导出期间内存仅持有单张照片（无 `[Data]` 整组展开、无 Base64 膨胀），支持随时取消与实时进度。
    /// - 离线备份完整包含 `LocalHealthLinkEntity`（心率/训练标识）与 `LocalHealthWalkEntity`（Apple 健康补录），供用户本机换机无损恢复；
    ///   恢复时严格路由回独立的本机专属健康库 `DogWalkLocalHealth.store`，永不写入 CloudKit。
    static func exportStreamingBackupAsync(
        container: ModelContainer,
        settingsSnapshot: AppBackupSettingsDTO,
        includeMedia: Bool = true,
        onProgress: @escaping @Sendable @MainActor (BackupTransferProgress) -> Void = { _ in }
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            await onProgress(BackupTransferProgress(fraction: 0.02, stageText: "正在准备备份元数据…"))

            let writer = try StreamingBackupArchiveWriter()

            struct DogExportRef: Sendable {
                let id: UUID
                let persistentID: PersistentIdentifier
                let name: String
                let breed: String
                let birthday: Date?
                let energyLevel: EnergyLevel
                let customDailyGoalMinutes: Int?
                let customPuppyCapMinutes: Int?
            }

            struct PhotoExportRef: Sendable {
                let persistentID: PersistentIdentifier
                let sortOrder: Int
                let createdAt: Date
            }

            struct WalkExportRef: Sendable {
                let id: UUID
                let persistentID: PersistentIdentifier
                let startDate: Date
                let photoCount: Int
            }

            struct TripExportRef: Sendable {
                let id: UUID
                let title: String
                let startDate: Date
                let endDate: Date
                let city: String?
                let coverAssetID: String?
                let note: String?
                let walkIDs: [UUID]
                let updatedAt: Date
                let entryRefs: [(id: UUID, persistentID: PersistentIdentifier)]
            }

            // 第一阶段：使用短生命周期上下文仅拉取轻量索引与非图片数据，不触发任何照片 Blob 故障加载。
            let dogRefs: [DogExportRef]
            let walkerDTOs: [WalkerDTO]
            let socialItemDTOs: [SocialItemDTO]
            let weightDTOs: [WeightEntryDTO]
            let exposureDTOs: [SocialExposureDTO]
            let eventsByWalk: [UUID: [WalkEventDTO]]
            let standaloneEvents: [WalkEventDTO]
            let localHealthLinkMap: [UUID: (hkWorkoutID: UUID?, averageHeartRate: Double?, stepCount: Int?, estimatedDistance: Bool?)]
            let localHealthWalkDTOs: [WalkRecordDTO]
            let walkRefs: [WalkExportRef]
            let tripRefs: [TripExportRef]
            let walkPhotoRefsByOwner: [UUID: [PhotoExportRef]]
            let tripPhotoRefsByOwner: [UUID: [PhotoExportRef]]

            do {
                let metaCtx = ModelContext(container)
                metaCtx.autosaveEnabled = false

                let dogs = try metaCtx.fetch(FetchDescriptor<DogEntity>())
                dogRefs = dogs.map {
                    DogExportRef(
                        id: $0.id,
                        persistentID: $0.persistentModelID,
                        name: $0.name,
                        breed: $0.breed,
                        birthday: $0.birthday,
                        energyLevel: $0.energyLevel,
                        customDailyGoalMinutes: $0.customDailyGoalMinutes,
                        customPuppyCapMinutes: $0.customPuppyCapMinutes
                    )
                }

                walkerDTOs = try metaCtx.fetch(FetchDescriptor<WalkerEntity>()).map { $0.toDTO() }
                socialItemDTOs = try metaCtx.fetch(FetchDescriptor<SocialItemEntity>()).map { $0.toDTO() }
                weightDTOs = try metaCtx.fetch(FetchDescriptor<WeightEntryEntity>()).map { $0.toDTO() }
                exposureDTOs = try metaCtx.fetch(FetchDescriptor<SocialExposureEntity>()).map { $0.toDTO() }

                let events = try metaCtx.fetch(FetchDescriptor<WalkEventEntity>())
                eventsByWalk = Dictionary(grouping: events.compactMap { $0.walkID != nil ? $0.toDTO() : nil }, by: { $0.walkID! })
                standaloneEvents = events.filter { $0.walkID == nil }.map { $0.toDTO() }

                let links = LocalHealthBoundary.linksByWalkID(in: metaCtx)
                localHealthLinkMap = links.mapValues { ($0.hkWorkoutID, $0.averageHeartRate, $0.stepCount, $0.estimatedDistance) }

                let localWalks = try metaCtx.fetch(FetchDescriptor<LocalHealthWalkEntity>())
                localHealthWalkDTOs = localWalks.map { lw in
                    lw.toDTO(events: eventsByWalk[lw.id] ?? [])
                }

                let walks = try metaCtx.fetch(FetchDescriptor<WalkEntity>())
                    .sorted { $0.startDate > $1.startDate }
                walkRefs = walks.map {
                    WalkExportRef(
                        id: $0.id,
                        persistentID: $0.persistentModelID,
                        startDate: $0.startDate,
                        photoCount: $0.photoCount
                    )
                }

                let trips = try metaCtx.fetch(FetchDescriptor<TripEntity>())
                let tripEntries = try metaCtx.fetch(FetchDescriptor<TripEntryEntity>())
                let entriesByTrip = Dictionary(grouping: tripEntries, by: \.tripID)
                tripRefs = trips.map { t in
                    TripExportRef(
                        id: t.id,
                        title: t.title,
                        startDate: t.startDate,
                        endDate: t.endDate,
                        city: t.city,
                        coverAssetID: t.coverAssetID,
                        note: t.note,
                        walkIDs: t.walkIDs,
                        updatedAt: t.updatedAt,
                        entryRefs: (entriesByTrip[t.id] ?? []).map { ($0.id, $0.persistentModelID) }
                    )
                }

                if includeMedia {
                    let allPhotos = try metaCtx.fetch(FetchDescriptor<MediaPhotoEntity>())
                    var byWalk: [UUID: [PhotoExportRef]] = [:]
                    var byTrip: [UUID: [PhotoExportRef]] = [:]
                    for p in allPhotos {
                        let ref = PhotoExportRef(persistentID: p.persistentModelID, sortOrder: p.sortOrder, createdAt: p.createdAt)
                        if p.ownerKind == MediaPhotoEntity.walkOwnerKind {
                            byWalk[p.ownerID, default: []].append(ref)
                        } else if p.ownerKind == MediaPhotoEntity.tripEntryOwnerKind {
                            byTrip[p.ownerID, default: []].append(ref)
                        }
                    }
                    let sortClosure: (PhotoExportRef, PhotoExportRef) -> Bool = { a, b in
                        a.sortOrder != b.sortOrder ? a.sortOrder < b.sortOrder : a.createdAt < b.createdAt
                    }
                    walkPhotoRefsByOwner = byWalk.mapValues { $0.sorted(by: sortClosure) }
                    tripPhotoRefsByOwner = byTrip.mapValues { $0.sorted(by: sortClosure) }
                } else {
                    walkPhotoRefsByOwner = [:]
                    tripPhotoRefsByOwner = [:]
                }
            }

            let totalPhotoCount = walkPhotoRefsByOwner.values.reduce(0) { $0 + $1.count }
                + tripPhotoRefsByOwner.values.reduce(0) { $0 + $1.count }
            let totalSteps = max(1, dogRefs.count + walkRefs.count + tripRefs.count + totalPhotoCount + 1)
            var completedSteps = 0

            // 第二阶段：逐只狗狗导出（如需媒体则单独读取头像写入 ZIP 并立即释放内存）。
            var dogDTOs: [DogProfileDTO] = []
            dogDTOs.reserveCapacity(dogRefs.count)
            for ref in dogRefs {
                try Task.checkCancellation()
                var avatarPath: String? = nil
                if includeMedia {
                    try autoreleasepool {
                        let ctx = ModelContext(container)
                        ctx.autosaveEnabled = false
                        if let dog = ctx.model(for: ref.persistentID) as? DogEntity,
                           let avatar = dog.avatarData, !avatar.isEmpty {
                            avatarPath = try writer.addMediaEntry(path: "media/dog_\(ref.id.uuidString).bin", data: avatar)
                        }
                    }
                }
                dogDTOs.append(DogProfileDTO(
                    id: ref.id,
                    name: ref.name,
                    breed: ref.breed,
                    birthday: ref.birthday,
                    energyLevel: ref.energyLevel,
                    customDailyGoalMinutes: ref.customDailyGoalMinutes,
                    customPuppyCapMinutes: ref.customPuppyCapMinutes,
                    avatarMediaPath: avatarPath
                ))
                completedSteps += 1
                await onProgress(BackupTransferProgress(
                    fraction: min(0.92, Double(completedSteps) / Double(totalSteps)),
                    stageText: "正在导出狗狗档案 \(dogDTOs.count)/\(dogRefs.count)…"
                ))
            }

            // 第三阶段：逐条遛狗记录与逐张独立 MediaPhotoEntity 流式写入 ZIP，每张写完立即释放外部存储 Blob。
            var walkDTOs: [WalkRecordDTO] = []
            walkDTOs.reserveCapacity(walkRefs.count + localHealthWalkDTOs.count)
            for (idx, ref) in walkRefs.enumerated() {
                try Task.checkCancellation()

                var mediaPaths: [String] = []
                if includeMedia {
                    let photoRefs = walkPhotoRefsByOwner[ref.id] ?? []
                    if !photoRefs.isEmpty {
                        for (photoIdx, pRef) in photoRefs.enumerated() {
                            try Task.checkCancellation()
                            try autoreleasepool {
                                let pCtx = ModelContext(container)
                                pCtx.autosaveEnabled = false
                                if let photo = pCtx.model(for: pRef.persistentID) as? MediaPhotoEntity, !photo.imageData.isEmpty {
                                    let path = "media/walk_\(ref.id.uuidString)_\(photoIdx).bin"
                                    try writer.addMediaEntry(path: path, data: photo.imageData)
                                    mediaPaths.append(path)
                                }
                            }
                            completedSteps += 1
                            if photoIdx % 4 == 0 || photoIdx == photoRefs.count - 1 {
                                await onProgress(BackupTransferProgress(
                                    fraction: min(0.92, Double(completedSteps) / Double(totalSteps)),
                                    stageText: "正在打包遛狗照片 \(idx + 1)/\(walkRefs.count)（第 \(photoIdx + 1)/\(photoRefs.count) 张）…"
                                ))
                            }
                        }
                    } else if ref.photoCount > 0 {
                        // 兜底兼容尚未迁移的存量 inlinePhotoDatas
                        try autoreleasepool {
                            let legCtx = ModelContext(container)
                            legCtx.autosaveEnabled = false
                            if let walk = legCtx.model(for: ref.persistentID) as? WalkEntity {
                                for (photoIdx, data) in walk.inlinePhotoDatas.enumerated() {
                                    try Task.checkCancellation()
                                    let path = "media/walk_\(ref.id.uuidString)_\(photoIdx).bin"
                                    try writer.addMediaEntry(path: path, data: data)
                                    mediaPaths.append(path)
                                }
                            }
                        }
                    }
                }

                let dto: WalkRecordDTO? = autoreleasepool {
                    let ctx = ModelContext(container)
                    ctx.autosaveEnabled = false
                    guard let walk = ctx.model(for: ref.persistentID) as? WalkEntity else { return nil }
                    let link = localHealthLinkMap[walk.id]
                    let dogPts = walk.dogRoutePoints
                    return WalkRecordDTO(
                        id: walk.id,
                        startDate: walk.startDate,
                        endDate: walk.endDate,
                        activeSeconds: walk.activeSeconds,
                        distanceMeters: walk.distanceMeters,
                        stepCount: link?.stepCount, estimatedDistance: link?.estimatedDistance,
                        averageHeartRate: link?.averageHeartRate ?? walk.averageHeartRate,
                        source: walk.source,
                        walkerID: walk.walkerID,
                        walkerName: walk.walkerName,
                        hkWorkoutID: link?.hkWorkoutID ?? walk.hkWorkoutID,
                        dogIDs: walk.dogIDs,
                        tripID: walk.tripID,
                        placeName: walk.placeName,
                        placeEdited: walk.placeEdited,
                        cityName: walk.cityName,
                        note: walk.note,
                        events: eventsByWalk[walk.id] ?? [],
                        points: walk.routePoints,
                        bounds: walk.geoBounds,
                        photoAssetIDs: includeMedia && !walk.photoAssetIDs.isEmpty ? walk.photoAssetIDs : nil,
                        inlinePhotosBase64: nil,
                        inlinePhotoMediaPaths: mediaPaths.isEmpty ? nil : mediaPaths,
                        updatedAt: walk.updatedAt,
                        dogPoints: dogPts.isEmpty ? nil : dogPts,
                        dogDistanceMeters: walk.dogDistanceMeters,
                        dogActivity: walk.dogActivity,
                        collarSessionID: walk.collarSessionIDValue
                    )
                }
                if let dto {
                    walkDTOs.append(dto)
                }
                completedSteps += 1
                await onProgress(BackupTransferProgress(
                    fraction: min(0.92, Double(completedSteps) / Double(totalSteps)),
                    stageText: "正在打包遛狗记录 \(idx + 1)/\(walkRefs.count)…"
                ))
            }

            walkDTOs.append(contentsOf: localHealthWalkDTOs)
            walkDTOs.sort { $0.startDate > $1.startDate }

            // 第四阶段：逐篇旅行与逐张旅行日记照片流式写入 ZIP。
            var tripDTOs: [TripDTO] = []
            tripDTOs.reserveCapacity(tripRefs.count)
            for (tIdx, ref) in tripRefs.enumerated() {
                try Task.checkCancellation()
                var entryDTOs: [TripEntryDTO] = []
                entryDTOs.reserveCapacity(ref.entryRefs.count)
                for (entryID, entryPID) in ref.entryRefs {
                    try Task.checkCancellation()
                    var mediaPaths: [String] = []
                    if includeMedia {
                        let photoRefs = tripPhotoRefsByOwner[entryID] ?? []
                        if !photoRefs.isEmpty {
                            for (photoIdx, pRef) in photoRefs.enumerated() {
                                try Task.checkCancellation()
                                try autoreleasepool {
                                    let pCtx = ModelContext(container)
                                    pCtx.autosaveEnabled = false
                                    if let photo = pCtx.model(for: pRef.persistentID) as? MediaPhotoEntity, !photo.imageData.isEmpty {
                                        let path = "media/trip_\(entryID.uuidString)_\(photoIdx).bin"
                                        try writer.addMediaEntry(path: path, data: photo.imageData)
                                        mediaPaths.append(path)
                                    }
                                }
                                completedSteps += 1
                            }
                        } else {
                            try autoreleasepool {
                                let legCtx = ModelContext(container)
                                legCtx.autosaveEnabled = false
                                if let entry = legCtx.model(for: entryPID) as? TripEntryEntity {
                                    for (photoIdx, data) in entry.inlinePhotoDatas.enumerated() {
                                        try Task.checkCancellation()
                                        let path = "media/trip_\(entryID.uuidString)_\(photoIdx).bin"
                                        try writer.addMediaEntry(path: path, data: data)
                                        mediaPaths.append(path)
                                    }
                                }
                            }
                        }
                    }

                    let entryDTO: TripEntryDTO? = autoreleasepool {
                        let ctx = ModelContext(container)
                        ctx.autosaveEnabled = false
                        guard let entry = ctx.model(for: entryPID) as? TripEntryEntity else { return nil }
                        return TripEntryDTO(
                            id: entry.id,
                            day: entry.day,
                            text: entry.text,
                            photoAssetIDs: entry.photoAssetIDs,
                            inlinePhotosBase64: nil,
                            inlinePhotoMediaPaths: mediaPaths.isEmpty ? nil : mediaPaths
                        )
                    }
                    if let entryDTO { entryDTOs.append(entryDTO) }
                }
                tripDTOs.append(TripDTO(
                    id: ref.id,
                    title: ref.title,
                    startDate: ref.startDate,
                    endDate: ref.endDate,
                    city: ref.city,
                    coverAssetID: ref.coverAssetID,
                    note: ref.note,
                    walkIDs: ref.walkIDs,
                    entries: entryDTOs,
                    updatedAt: ref.updatedAt
                ))
                completedSteps += 1
                await onProgress(BackupTransferProgress(
                    fraction: min(0.95, Double(completedSteps) / Double(totalSteps)),
                    stageText: "正在打包旅行日记 \(tIdx + 1)/\(tripRefs.count)…"
                ))
            }

            try Task.checkCancellation()
            await onProgress(BackupTransferProgress(fraction: 0.96, stageText: "正在写入索引与完整性校验…"))

            let envelope = DogWalkTransferEnvelope(
                isFullBackup: true,
                dogs: dogDTOs,
                walkers: walkerDTOs,
                walks: walkDTOs,
                standaloneEvents: standaloneEvents,
                trips: tripDTOs,
                weights: weightDTOs,
                socialItems: socialItemDTOs,
                socialExposures: exposureDTOs,
                settings: settingsSnapshot
            )
            let url = try writer.finish(envelope: envelope, includeMedia: includeMedia)
            await onProgress(BackupTransferProgress(fraction: 1.0, stageText: "备份已生成"))
            return url
        }.value
    }

    /// 兼容历史同步分卷导出调用（仍包含 LocalHealthLinkEntity、LocalHealthWalkEntity 与 MediaPhotoEntity）。
    @MainActor
    static func exportFullBackup(context: ModelContext) throws -> URL {
        try exportBackupVolumes(context: context, singleFileOnly: true)[0]
    }

    @MainActor
    static func exportBackupVolumes(
        context: ModelContext,
        includeMedia: Bool = true,
        singleFileOnly: Bool = false
    ) throws -> [URL] {
        let dogs = try context.fetch(FetchDescriptor<DogEntity>())
        let walkers = try context.fetch(FetchDescriptor<WalkerEntity>())
        let walks = try context.fetch(FetchDescriptor<WalkEntity>())
            .sorted { $0.startDate > $1.startDate }
        let localHealthWalks = try context.fetch(FetchDescriptor<LocalHealthWalkEntity>())
        let localHealthLinks = LocalHealthBoundary.linksByWalkID(in: context)
        let events = try context.fetch(FetchDescriptor<WalkEventEntity>())
        let trips = try context.fetch(FetchDescriptor<TripEntity>())
        let tripEntries = try context.fetch(FetchDescriptor<TripEntryEntity>())
        let weights = try context.fetch(FetchDescriptor<WeightEntryEntity>())
        let socialItems = try context.fetch(FetchDescriptor<SocialItemEntity>())
        let exposures = try context.fetch(FetchDescriptor<SocialExposureEntity>())

        let eventsByWalk = Dictionary(grouping: events.compactMap { $0.walkID != nil ? $0.toDTO() : nil }, by: { $0.walkID! })
        let standaloneEvents = events.filter { $0.walkID == nil }.map { $0.toDTO() }
        let entriesByTrip = Dictionary(grouping: tripEntries, by: \.tripID)

        let writer = try BackupVolumeWriter(
            settings: AppSettingsStore.shared.exportBackupSettings(),
            preferredSize: singleFileOnly ? TransferFile.packageLimit : 48 * 1024 * 1024
        )
        for dog in dogs {
            if includeMedia, let avatar = dog.avatarData { try TransferFile.checkMediaSize([avatar]) }
            try writer.append(dog.toDTO(includeMedia: includeMedia), to: \.dogs)
        }
        for walker in walkers { try writer.append(walker.toDTO(), to: \.walkers) }
        for item in socialItems { try writer.append(item.toDTO(), to: \.socialItems) }

        var allWalkDTOs: [WalkRecordDTO] = []
        allWalkDTOs.reserveCapacity(walks.count + localHealthWalks.count)
        for walk in walks {
            let photos: [Data]
            if includeMedia {
                let stored = MediaPhotoStore.photos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: context).map(\.imageData)
                photos = stored.isEmpty ? walk.inlinePhotoDatas : stored
                try TransferFile.checkMediaSize(photos)
            } else {
                photos = []
            }
            var dto = walk.toDTO(events: eventsByWalk[walk.id] ?? [], includeMedia: includeMedia, photoDatas: photos)
            if let link = localHealthLinks[walk.id] {
                dto.stepCount = link.stepCount
                dto.estimatedDistance = link.estimatedDistance
                dto.averageHeartRate = link.averageHeartRate ?? dto.averageHeartRate
                dto.hkWorkoutID = link.hkWorkoutID ?? dto.hkWorkoutID
            }
            allWalkDTOs.append(dto)
        }
        for lw in localHealthWalks {
            allWalkDTOs.append(lw.toDTO(events: eventsByWalk[lw.id] ?? []))
        }
        allWalkDTOs.sort { $0.startDate > $1.startDate }
        for walkDTO in allWalkDTOs {
            try writer.append(walkDTO, to: \.walks)
        }

        for event in standaloneEvents { try writer.append(event, to: \.standaloneEvents) }
        for trip in trips {
            let entries = entriesByTrip[trip.id] ?? []
            var entryDTOs: [TripEntryDTO] = []
            var allTripPhotos: [Data] = []
            for entry in entries {
                let photos: [Data]
                if includeMedia {
                    let stored = MediaPhotoStore.photos(ownerKind: MediaPhotoEntity.tripEntryOwnerKind, ownerID: entry.id, in: context).map(\.imageData)
                    photos = stored.isEmpty ? entry.inlinePhotoDatas : stored
                    allTripPhotos.append(contentsOf: photos)
                } else {
                    photos = []
                }
                entryDTOs.append(entry.toDTO(includeMedia: includeMedia, photoDatas: photos))
            }
            if includeMedia { try TransferFile.checkMediaSize(allTripPhotos) }
            try writer.append(trip.toDTO(entries: entryDTOs), to: \.trips)
        }
        for weight in weights { try writer.append(weight.toDTO(), to: \.weights) }
        for exposure in exposures { try writer.append(exposure.toDTO(), to: \.socialExposures) }
        return try writer.finish(includeMedia: includeMedia, singleFileOnly: singleFileOnly)
    }

    /// 导出单次遛狗分享包（不包含个人 Apple 健康心率/训练标识；媒体超过 16 MiB 自动使用 v2 流式 ZIP 避免内存峰值）。
    @MainActor
    static func exportSingleWalkPackage(
        _ walk: WalkEntity,
        events: [WalkEventEntity],
        dogDTOs: [DogProfileDTO],
        context: ModelContext? = nil
    ) throws -> URL {
        let filename = "遛狗-\(ChineseFormat.dayKey(walk.startDate))-\(walk.id.uuidString.prefix(6)).dogwalk"
        let ctx = context ?? DogWalkModelContainer.shared.mainContext
        let storedPhotos = MediaPhotoStore.photos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: ctx)
        let photoDatas = storedPhotos.isEmpty ? walk.inlinePhotoDatas : storedPhotos.map(\.imageData)
        let totalRawMediaBytes = photoDatas.reduce(0) { $0 + $1.count }

        if totalRawMediaBytes > 16 * 1024 * 1024 {
            let writer = try StreamingBackupArchiveWriter()
            var paths: [String] = []
            for (idx, data) in photoDatas.enumerated() {
                let path = "media/walk_\(walk.id.uuidString)_\(idx).bin"
                try writer.addMediaEntry(path: path, data: data)
                paths.append(path)
            }
            var dto = walk.toDTO(events: events.map { $0.toDTO() }, includeMedia: false)
            dto.photoAssetIDs = walk.photoAssetIDs.isEmpty ? nil : walk.photoAssetIDs
            dto.inlinePhotoMediaPaths = paths
            let envelope = DogWalkTransferEnvelope(isFullBackup: false, dogs: dogDTOs, walks: [dto])
            return try writer.finish(envelope: envelope, includeMedia: true, customFilename: filename)
        }

        try TransferFile.checkMediaSize(photoDatas)
        let dto = walk.toDTO(events: events.map { $0.toDTO() }, includeMedia: true, photoDatas: photoDatas)
        let envelope = DogWalkTransferEnvelope(isFullBackup: false, dogs: dogDTOs, walks: [dto])
        let data = try DogWalkJSON.makeEncoder(prettyPrinted: true).encode(envelope)
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try TransferFile.write(data, to: outURL)
        return outURL
    }

    @MainActor
    static func exportSingleWalkGPX(_ walk: WalkEntity, events: [WalkEventEntity]) throws -> URL {
        let dto = walk.toDTO(events: events.map { $0.toDTO() })
        let gpx = GPXCodec.exportGPX(for: dto)
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("遛狗-\(ChineseFormat.dayKey(walk.startDate))-\(walk.id.uuidString.prefix(6)).gpx")
        try TransferFile.write(Data(gpx.utf8), to: outURL)
        return outURL
    }

    /// 后台解析导入文件预览：
    /// - v2 流式 ZIP `.dogwalk` 仅读取 Central Directory 与轻量 `archive.json`，零媒体载入内存；
    /// - v1 JSON（单卷/分卷）与 GPX/XML 在后台线程解析，彻底解放主线程。
    static func parseImportFileAsync(url: URL, container: ModelContainer) async throws -> ImportPreviewSummary {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let access = SecurityScopedArchiveAccess(url: url)
            let ext = url.pathExtension.lowercased()

            let envelope: DogWalkTransferEnvelope
            let formatVersion: Int
            let mediaCount: Int
            let mediaBytes: UInt64
            let retainedAccess: SecurityScopedArchiveAccess?
            var gpxSettled: Bool?

            if ext != "gpx", ext != "xml", try StreamingBackupArchiveReader.isZipArchive(at: url) {
                let reader = try StreamingBackupArchiveReader(url: url)
                defer { reader.close() }
                let manifest = try reader.readManifest()
                envelope = try reader.readEnvelope()
                formatVersion = manifest?.formatVersion ?? 2
                mediaCount = manifest?.mediaEntryCount ?? reader.entriesByPath.keys.filter { $0.hasPrefix("media/") }.count
                mediaBytes = manifest?.totalMediaBytes ?? reader.entriesByPath.values
                    .filter { $0.path.hasPrefix("media/") }
                    .reduce(0) { $0 + UInt64($1.uncompressedSize) }
                retainedAccess = access
            } else {
                defer { access.release() }
                let data = try TransferFile.read(url)
                if ext == "gpx" || ext == "xml" {
                    let (walk, settled) = try GPXCodec.parseWithSummary(data: data, defaultWalkerName: "代遛/外部导入")
                    gpxSettled = settled
                    envelope = DogWalkTransferEnvelope(isFullBackup: false, walks: [walk])
                } else {
                    envelope = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
                }
                formatVersion = 1
                mediaCount = 0
                mediaBytes = 0
                retainedAccess = nil
            }

            let (newCount, dupCount, recoverableIDs) = try autoreleasepool {
                let ctx = ModelContext(container)
                ctx.autosaveEnabled = false
                let counts = computeImportCounts(envelope: envelope, context: ctx)
                let ids = try missingHealthLinkIDs(in: envelope, context: ctx)
                return (counts.newCount, counts.dupCount, ids)
            }

            return ImportPreviewSummary(
                sourceFilename: url.lastPathComponent,
                envelope: envelope,
                newWalkCount: newCount,
                duplicateWalkCount: dupCount,
                recoverableHealthLinkIDs: recoverableIDs,
                archiveFormatVersion: formatVersion,
                mediaEntryCount: mediaCount,
                totalMediaBytes: mediaBytes,
                streamingArchiveAccess: retainedAccess,
                gpxSettled: gpxSettled
            )
        }.value
    }

    /// 后台逐张流式恢复 / 导入：
    /// - 每张照片单独按需读取为 1 条 `MediaPhotoEntity`（单 Blob `@Attribute(.externalStorage)`）落盘并立即释放内存；
    /// - 重复记录零媒体读取；支持随时取消，取消时自动清理半途照片，再次导入同文件按 UUID 续传去重。
    static func commitImportAsync(
        preview: ImportPreviewSummary,
        overrideDogIDs: [UUID]?,
        overrideWalkerID: UUID?,
        overrideWalkerName: String?,
        restoreSettings: Bool,
        forceImportTimeOverlaps: Bool,
        container: ModelContainer,
        restoreMissingHealthLinks: Bool = false,
        onProgress: @escaping @Sendable @MainActor (BackupTransferProgress) -> Void = { _ in }
    ) async throws -> ImportCommitOutcome {
        let outcome: ImportCommitOutcome = try await Task.detached(priority: .userInitiated) {
            let envelope = preview.envelope
            let reader: StreamingBackupArchiveReader? = try preview.streamingArchiveAccess.map {
                try StreamingBackupArchiveReader(url: $0.url)
            }
            defer { reader?.close() }

            let totalWalkPhotos = envelope.walks.reduce(0) { acc, w in
                acc + max(w.inlinePhotoMediaPaths?.count ?? 0, w.inlinePhotosBase64?.count ?? 0)
            }
            let totalTripPhotos = envelope.trips.reduce(0) { acc, t in
                acc + t.entries.reduce(0) { $0 + max($1.inlinePhotoMediaPaths?.count ?? 0, $1.inlinePhotosBase64?.count ?? 0) }
            }
            let totalSteps = max(
                1,
                envelope.dogs.count
                    + envelope.walks.count
                    + totalWalkPhotos
                    + envelope.trips.count
                    + totalTripPhotos
                    + (envelope.standaloneEvents.isEmpty && envelope.weights.isEmpty && envelope.socialExposures.isEmpty ? 0 : 1)
            )
            var doneSteps = 0

            // 1. 恢复狗狗档案（含按需读取的头像）、遛狗人、自定义社会化清单项，并收集全局已有 ID 与去重指纹。
            await onProgress(BackupTransferProgress(fraction: 0.02, stageText: "正在同步档案与索引…"))

            var fingerprints: [ExistingWalkFingerprint] = []
            var existingEventIDs: Set<UUID> = []
            var existingExposureIDs: Set<UUID> = []
            var existingWeightIDs: Set<UUID> = []
            var existingTripIDs: Set<UUID> = []
            var existingTripEntryIDs: Set<UUID> = []

            try autoreleasepool {
                let metaCtx = ModelContext(container)
                metaCtx.autosaveEnabled = false

                let existingDogs = try metaCtx.fetch(FetchDescriptor<DogEntity>())
                let existingDogsByID = Dictionary(existingDogs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for dog in envelope.dogs {
                    if Task.isCancelled { break }
                    let needsAvatar = (existingDogsByID[dog.id]?.avatarData == nil)
                    let decodedAvatar: Data? = needsAvatar ? try resolveAvatarData(for: dog, reader: reader) : nil
                    if let existing = existingDogsByID[dog.id] {
                        if existing.avatarData == nil, let decodedAvatar {
                            existing.avatarData = decodedAvatar
                        }
                    } else {
                        metaCtx.insert(DogEntity(
                            id: dog.id,
                            name: dog.name,
                            breed: dog.breed,
                            birthday: dog.birthday,
                            energyLevel: dog.energyLevel,
                            customDailyGoalMinutes: dog.customDailyGoalMinutes,
                            customPuppyCapMinutes: dog.customPuppyCapMinutes,
                            avatarData: decodedAvatar
                        ))
                    }
                    doneSteps += 1
                }

                let existingWalkers = try metaCtx.fetch(FetchDescriptor<WalkerEntity>())
                let existingWalkerIDs = Set(existingWalkers.map(\.id))
                let existingMe = existingWalkers.first(where: \.isMe)
                for walker in envelope.walkers where !existingWalkerIDs.contains(walker.id) {
                    if walker.isMe, let existingMe, existingMe.name == walker.name {
                        continue
                    }
                    metaCtx.insert(WalkerEntity(id: walker.id, name: walker.name, isMe: existingMe == nil && walker.isMe))
                }

                let existingSocialItems = try metaCtx.fetch(FetchDescriptor<SocialItemEntity>())
                let existingSocialItemIDs = Set(existingSocialItems.map(\.id))
                var maxSortOrder = existingSocialItems.map(\.sortOrder).max() ?? 40
                for item in envelope.socialItems where !existingSocialItemIDs.contains(item.id) {
                    maxSortOrder += 1
                    metaCtx.insert(SocialItemEntity(
                        id: item.id,
                        category: item.category,
                        title: item.title,
                        builtin: item.builtin,
                        sortOrder: maxSortOrder
                    ))
                }

                try metaCtx.save()

                fingerprints = buildExistingWalkFingerprints(in: metaCtx)
                existingEventIDs = Set((try metaCtx.fetch(FetchDescriptor<WalkEventEntity>())).map(\.id))
                existingExposureIDs = Set((try metaCtx.fetch(FetchDescriptor<SocialExposureEntity>())).map(\.id))
                existingWeightIDs = Set((try metaCtx.fetch(FetchDescriptor<WeightEntryEntity>())).map(\.id))
                existingTripIDs = Set((try metaCtx.fetch(FetchDescriptor<TripEntity>())).map(\.id))
                existingTripEntryIDs = Set((try metaCtx.fetch(FetchDescriptor<TripEntryEntity>())).map(\.id))
            }

            if Task.isCancelled {
                return ImportCommitOutcome(importedWalkIDs: [], cancelled: true)
            }

            let envelopeExposureKeys: Set<String> = Set(envelope.socialExposures.map {
                "\($0.walkID?.uuidString ?? "")|\($0.dogID.uuidString)|\($0.itemID.uuidString)|\(Int($0.date.timeIntervalSince1970))"
            })

            // 2. 逐条恢复遛狗记录：照片逐张流式写入独立 MediaPhotoEntity 并立即释放内存；无图记录按 20 条分批提交。
            var importedWalkIDs: [UUID] = []
            var pendingLightWalks: [(walk: WalkRecordDTO, photoCount: Int)] = []

            func flushLightWalkBatch() throws {
                guard !pendingLightWalks.isEmpty else { return }
                let batch = pendingLightWalks
                pendingLightWalks.removeAll(keepingCapacity: true)
                try autoreleasepool {
                    let ctx = ModelContext(container)
                    ctx.autosaveEnabled = false
                    for item in batch {
                        insertWalkRecord(
                            item.walk,
                            photoCount: item.photoCount,
                            envelope: envelope,
                            overrideDogIDs: overrideDogIDs,
                            overrideWalkerID: overrideWalkerID,
                            overrideWalkerName: overrideWalkerName,
                            existingEventIDs: &existingEventIDs,
                            existingExposureIDs: &existingExposureIDs,
                            envelopeExposureKeys: envelopeExposureKeys,
                            in: ctx
                        )
                    }
                    try ctx.save()
                }
            }

            for (index, walk) in envelope.walks.enumerated() {
                if Task.isCancelled {
                    try flushLightWalkBatch()
                    return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
                }

                let mediaPaths = walk.inlinePhotoMediaPaths ?? []
                let base64List = walk.inlinePhotosBase64 ?? []
                let expectedPhotos = !mediaPaths.isEmpty ? mediaPaths.count : base64List.count

                // 预览中已存在的关联候选即使期间被删除，也不能作为新增记录恢复。
                if preview.recoverableHealthLinkIDs.contains(walk.id) {
                    doneSteps += 1 + expectedPhotos
                    continue
                }
                if let dup = DeduplicationEngine.findDuplicate(for: walk, against: fingerprints, checkTimeOverlap: !envelope.isBackupArchive) {
                    switch dup {
                    case .exactID, .exactHealthKitID:
                        doneSteps += 1 + expectedPhotos
                        continue
                    case .timeOverlap:
                        if !forceImportTimeOverlaps {
                            doneSteps += 1 + expectedPhotos
                            continue
                        }
                    }
                }

                let dogIDs = (overrideDogIDs?.isEmpty == false ? overrideDogIDs! : walk.dogIDs)
                var savedPhotoCount = 0

                if expectedPhotos > 0 && walk.source != .healthKit {
                    try flushLightWalkBatch()
                    let streamResult = try await streamPersistPhotos(
                        ownerKind: MediaPhotoEntity.walkOwnerKind,
                        ownerID: walk.id,
                        assetIDs: walk.photoAssetIDs ?? [],
                        paths: mediaPaths,
                        base64List: base64List,
                        reader: reader,
                        container: container
                    ) { photoIdx, total in
                        doneSteps += 1
                        if photoIdx % 4 == 0 || photoIdx == total - 1 {
                            await onProgress(BackupTransferProgress(
                                fraction: min(0.88, Double(doneSteps) / Double(totalSteps)),
                                stageText: "正在恢复遛狗记录 \(index + 1)/\(envelope.walks.count)（照片 \(photoIdx + 1)/\(total)）…"
                            ))
                        }
                    }
                    if streamResult.cancelled {
                        // 清理半途已落盘的照片，确保下次重导入本条记录无残留
                        autoreleasepool {
                            let cleanCtx = ModelContext(container)
                            MediaPhotoStore.deletePhotos(ownerKind: MediaPhotoEntity.walkOwnerKind, ownerID: walk.id, in: cleanCtx)
                            try? cleanCtx.save()
                        }
                        return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
                    }
                    savedPhotoCount = streamResult.savedCount

                    try autoreleasepool {
                        let ctx = ModelContext(container)
                        ctx.autosaveEnabled = false
                        insertWalkRecord(
                            walk,
                            photoCount: savedPhotoCount,
                            envelope: envelope,
                            overrideDogIDs: overrideDogIDs,
                            overrideWalkerID: overrideWalkerID,
                            overrideWalkerName: overrideWalkerName,
                            existingEventIDs: &existingEventIDs,
                            existingExposureIDs: &existingExposureIDs,
                            envelopeExposureKeys: envelopeExposureKeys,
                            in: ctx
                        )
                        try ctx.save()
                    }
                } else {
                    pendingLightWalks.append((walk, 0))
                    if pendingLightWalks.count >= 20 {
                        try flushLightWalkBatch()
                    }
                }

                fingerprints.append(ExistingWalkFingerprint(
                    id: walk.id,
                    hkWorkoutID: walk.hkWorkoutID,
                    startDate: walk.startDate,
                    endDate: walk.endDate,
                    dogIDs: dogIDs,
                    startCoordinate: walk.points.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) } ?? walk.bounds?.center
                ))
                importedWalkIDs.append(walk.id)
                doneSteps += 1

                await onProgress(BackupTransferProgress(
                    fraction: min(0.88, Double(doneSteps) / Double(totalSteps)),
                    stageText: "正在恢复遛狗记录 \(index + 1)/\(envelope.walks.count)…"
                ))
            }
            try flushLightWalkBatch()

            if Task.isCancelled {
                return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
            }

            // 3. 独立事件（规范化 reaction）、体重、社会化进度
            if !envelope.standaloneEvents.isEmpty || !envelope.weights.isEmpty || !envelope.socialExposures.isEmpty {
                try autoreleasepool {
                    let ctx = ModelContext(container)
                    ctx.autosaveEnabled = false
                    for ev in envelope.standaloneEvents where !existingEventIDs.contains(ev.id) {
                        existingEventIDs.insert(ev.id)
                        ctx.insert(WalkEventEntity(
                            id: ev.id,
                            walkID: nil,
                            type: ev.type,
                            timestamp: ev.timestamp,
                            latitude: ev.latitude,
                            longitude: ev.longitude,
                            stoolScore: ev.stoolScore,
                            dogID: envelope.eventOwner(ev, in: nil, overrideDogIDs: overrideDogIDs),
                            socialItemID: ev.socialItemID,
                            reaction: SocialReaction.recorded(for: ev.type, choice: ev.reaction),
                            note: ev.note
                        ))
                    }
                    for w in envelope.weights where !existingWeightIDs.contains(w.id) {
                        existingWeightIDs.insert(w.id)
                        ctx.insert(WeightEntryEntity(id: w.id, dogID: w.dogID, date: w.date, kg: w.kg, note: w.note))
                    }
                    for exp in envelope.socialExposures where !existingExposureIDs.contains(exp.id) {
                        existingExposureIDs.insert(exp.id)
                        ctx.insert(SocialExposureEntity(
                            id: exp.id,
                            dogID: exp.dogID,
                            itemID: exp.itemID,
                            date: exp.date,
                            reaction: exp.reaction,
                            walkID: exp.walkID,
                            note: exp.note
                        ))
                    }
                    try ctx.save()
                }
                doneSteps += 1
            }

            // 4. 旅行与旅行日记（照片同样逐张流式写入独立 MediaPhotoEntity）
            for (tIdx, t) in envelope.trips.enumerated() {
                if Task.isCancelled {
                    return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
                }

                if !existingTripIDs.contains(t.id) {
                    try autoreleasepool {
                        let ctx = ModelContext(container)
                        ctx.autosaveEnabled = false
                        ctx.insert(TripEntity(
                            id: t.id,
                            title: t.title,
                            startDate: t.startDate,
                            endDate: t.endDate,
                            city: t.city,
                            coverAssetID: t.coverAssetID,
                            note: t.note,
                            walkIDs: t.walkIDs,
                            updatedAt: t.updatedAt
                        ))
                        if !t.walkIDs.isEmpty {
                            let targetIDs = Set(t.walkIDs)
                            let existingWalks = try ctx.fetch(FetchDescriptor<WalkEntity>())
                            for walk in existingWalks where targetIDs.contains(walk.id) && walk.tripID == nil {
                                walk.tripID = t.id
                            }
                        }
                        try ctx.save()
                    }
                    existingTripIDs.insert(t.id)
                }

                for entry in t.entries where !existingTripEntryIDs.contains(entry.id) {
                    if Task.isCancelled {
                        return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
                    }
                    let streamResult = try await streamPersistPhotos(
                        ownerKind: MediaPhotoEntity.tripEntryOwnerKind,
                        ownerID: entry.id,
                        assetIDs: entry.photoAssetIDs,
                        paths: entry.inlinePhotoMediaPaths ?? [],
                        base64List: entry.inlinePhotosBase64 ?? [],
                        reader: reader,
                        container: container
                    ) { _, _ in
                        doneSteps += 1
                    }
                    if streamResult.cancelled {
                        autoreleasepool {
                            let cleanCtx = ModelContext(container)
                            MediaPhotoStore.deletePhotos(ownerKind: MediaPhotoEntity.tripEntryOwnerKind, ownerID: entry.id, in: cleanCtx)
                            try? cleanCtx.save()
                        }
                        return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: true)
                    }
                    try autoreleasepool {
                        let ctx = ModelContext(container)
                        ctx.autosaveEnabled = false
                        ctx.insert(TripEntryEntity(
                            id: entry.id,
                            tripID: t.id,
                            day: entry.day,
                            text: entry.text,
                            photoAssetIDs: entry.photoAssetIDs,
                            inlinePhotoDatas: []
                        ))
                        try ctx.save()
                    }
                    existingTripEntryIDs.insert(entry.id)
                }

                doneSteps += 1
                await onProgress(BackupTransferProgress(
                    fraction: min(0.98, Double(doneSteps) / Double(totalSteps)),
                    stageText: "正在恢复旅行日记 \(tIdx + 1)/\(envelope.trips.count)…"
                ))
            }

            var restoredLinks = 0
            if restoreMissingHealthLinks, !preview.recoverableHealthLinkIDs.isEmpty {
                try Task.checkCancellation()
                let ctx = ModelContext(container)
                ctx.autosaveEnabled = false
                let eligible = try missingHealthLinkIDs(in: envelope, context: ctx)
                    .intersection(preview.recoverableHealthLinkIDs)
                for walk in envelope.walks where eligible.contains(walk.id) {
                    ctx.insert(LocalHealthLinkEntity(
                        walkID: walk.id, hkWorkoutID: walk.hkWorkoutID, averageHeartRate: walk.averageHeartRate,
                        stepCount: walk.stepCount, estimatedDistance: walk.estimatedDistance
                    ))
                }
                try Task.checkCancellation()
                if !eligible.isEmpty { try ctx.save() }
                restoredLinks = eligible.count
            }
            await onProgress(BackupTransferProgress(fraction: 1.0, stageText: "恢复完成"))
            return ImportCommitOutcome(importedWalkIDs: importedWalkIDs, cancelled: false, restoredHealthLinkCount: restoredLinks)
        }.value

        if !outcome.cancelled, restoreSettings, let backupSettings = preview.envelope.settings {
            await MainActor.run {
                AppSettingsStore.shared.applyBackupSettings(backupSettings)
            }
        }
        return outcome
    }

    // MARK: - 同步单条导入接口（供手表 transferFile、Apple 健康单次补录等轻量场景使用）

    @MainActor
    @discardableResult
    static func commitImport(
        envelope: DogWalkTransferEnvelope,
        overrideDogIDs: [UUID]?,
        overrideWalker: WalkerEntity?,
        restoreSettings: Bool = false,
        forceImportTimeOverlaps: Bool = false,
        context: ModelContext
    ) throws -> Int {
        let importedIDs = try commitImportReturningWalkIDs(
            envelope: envelope,
            overrideDogIDs: overrideDogIDs,
            overrideWalker: overrideWalker,
            restoreSettings: restoreSettings,
            forceImportTimeOverlaps: forceImportTimeOverlaps,
            context: context
        )
        return importedIDs.count
    }

    /// 正式导入并返回本次新入库的 Walk UUID 列表：
    /// - 严格遵循 Issue #1 隐私边界：`.healthKit` 来源记录仅写入本机隔离库 `LocalHealthWalkEntity`；
    ///   其余记录写入 `WalkEntity` 时清空 `averageHeartRate`/`hkWorkoutID`，改存入本机隔离库 `LocalHealthLinkEntity`。
    /// - 照片统一存储为独立单 Blob `MediaPhotoEntity`，避免 `[Data]` 膨胀 SQLite。
    enum WatchImportIssue: Error { case overlapping, inconsistentID }

    @MainActor
    @discardableResult
    static func commitImportReturningWalkIDs(
        envelope: DogWalkTransferEnvelope,
        overrideDogIDs: [UUID]?,
        overrideWalker: WalkerEntity?,
        restoreSettings: Bool = false,
        forceImportTimeOverlaps: Bool = false,
        mergeWatchWithCollar: Bool = false,
        assistance: [UUID: (received: Int, used: Int)] = [:],
        context: ModelContext
    ) throws -> [UUID] {
        // 1. 恢复或合并狗狗档案（含压缩头像）
        let existingDogs = try context.fetch(FetchDescriptor<DogEntity>())
        let existingDogsByID = Dictionary(existingDogs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for dog in envelope.dogs {
            let decodedAvatar = dog.avatarDataBase64.flatMap { Data(base64Encoded: $0) }
            if let existing = existingDogsByID[dog.id] {
                if existing.avatarData == nil, let decodedAvatar {
                    existing.avatarData = decodedAvatar
                }
            } else {
                context.insert(DogEntity(
                    id: dog.id,
                    name: dog.name,
                    breed: dog.breed,
                    birthday: dog.birthday,
                    energyLevel: dog.energyLevel,
                    customDailyGoalMinutes: dog.customDailyGoalMinutes,
                    customPuppyCapMinutes: dog.customPuppyCapMinutes,
                    avatarData: decodedAvatar
                ))
            }
        }

        // 2. 合并遛狗人（避免重装恢复后产生两个“我”）
        let existingWalkers = try context.fetch(FetchDescriptor<WalkerEntity>())
        let existingWalkerIDs = Set(existingWalkers.map(\.id))
        let existingMe = existingWalkers.first(where: \.isMe)
        for walker in envelope.walkers where !existingWalkerIDs.contains(walker.id) {
            if walker.isMe, let existingMe, existingMe.name == walker.name {
                continue
            }
            context.insert(WalkerEntity(id: walker.id, name: walker.name, isMe: existingMe == nil && walker.isMe))
        }

        // 3. 恢复自定义社会化清单项
        let existingSocialItems = try context.fetch(FetchDescriptor<SocialItemEntity>())
        let existingSocialItemIDs = Set(existingSocialItems.map(\.id))
        var maxSortOrder = existingSocialItems.map(\.sortOrder).max() ?? 40
        for item in envelope.socialItems where !existingSocialItemIDs.contains(item.id) {
            maxSortOrder += 1
            context.insert(SocialItemEntity(
                id: item.id,
                category: item.category,
                title: item.title,
                builtin: item.builtin,
                sortOrder: maxSortOrder
            ))
        }

        // 4. 合并遛狗记录（跨 CloudKit 库与本机健康隔离库共同去重，并严格分流）
        let existingWalks = try context.fetch(FetchDescriptor<WalkEntity>())
        var walksByID = Dictionary(existingWalks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fingerprints = buildExistingWalkFingerprints(in: context)
        var existingEventIDs = Set((try context.fetch(FetchDescriptor<WalkEventEntity>())).map(\.id))
        let existingExposures = try context.fetch(FetchDescriptor<SocialExposureEntity>())
        var existingExposureIDs = Set(existingExposures.map(\.id))
        let envelopeExposureKeys: Set<String> = Set(envelope.socialExposures.map {
            "\($0.walkID?.uuidString ?? "")|\($0.dogID.uuidString)|\($0.itemID.uuidString)|\(Int($0.date.timeIntervalSince1970))"
        })

        var importedWalkIDs: [UUID] = []
        let localRows = try context.fetch(FetchDescriptor<LocalHealthWalkEntity>())
        var upgradedIDs: [UUID: UUID] = [:]
        for var walk in envelope.walks {
            let evidence = assistance[walk.id]
            var upgrade: WalkEntity?
            let merging = mergeWatchWithCollar && walk.source == .watch && !envelope.isBackupArchive
            if merging {
                // A fresh Watch or a pre-upgrade placeholder has no known profile.
                if walk.dogIDs.isEmpty || (walk.dogIDs.count == 1 && existingDogsByID[walk.dogIDs[0]] == nil) {
                    walk.dogIDs = []
                    for i in walk.events.indices { walk.events[i].dogID = nil }
                }
                let standalone = walksByID.values.filter { $0.source == .collar }.map {
                    CollarWalkCandidate(id: $0.id, startDate: $0.startDate, endDate: $0.endDate,
                                        dogIDs: $0.dogIDs, collarSessionID: $0.collarSessionIDValue)
                }
                if let id = CollarWalkMatcher.standaloneTarget(walk: walk, candidates: standalone) {
                    upgrade = walksByID[id]
                }
            }
            if let dup = DeduplicationEngine.findDuplicate(for: walk, against: fingerprints,
                checkTimeOverlap: !envelope.isBackupArchive && upgrade == nil) {
                switch dup {
                case .exactID(let id), .exactHealthKitID(let id):
                    guard merging else { continue }
                    let old = fingerprints.first { $0.id == id }
                    if let previous = old?.hkWorkoutID, let next = walk.hkWorkoutID, previous != next {
                        throw WatchImportIssue.inconsistentID
                    }
                    upgradedIDs[walk.id] = id
                    walk.id = id
                    let before = existingEventIDs.count
                    if let local = localRows.first(where: { $0.id == id }) {
                        // Keep the original private row and edits. Only Watch-authored
                        // events go through the normal event import below.
                        local.hkWorkoutID = local.hkWorkoutID ?? walk.hkWorkoutID
                        local.averageHeartRate = local.averageHeartRate ?? walk.averageHeartRate
                        local.stepCount = local.stepCount ?? walk.stepCount
                        local.estimatedDistance = local.estimatedDistance ?? walk.estimatedDistance
                        if local.dogIDs.isEmpty { local.dogIDs = walk.dogIDs }
                        if !local.hasRoute && !walk.points.isEmpty {
                            local.encodedRouteData = RouteCodec.encode(walk.points)
                            let bounds = GeoMath.bounds(for: walk.points)
                            local.minLat = bounds?.minLat
                            local.maxLat = bounds?.maxLat
                            local.minLon = bounds?.minLon
                            local.maxLon = bounds?.maxLon
                        }
                        walk.dogIDs = local.dogIDs
                    } else if let saved = walksByID[id] {
                        if !saved.hasRoute && !walk.points.isEmpty { saved.updateRoute(walk.points) }
                        let link = LocalHealthBoundary.link(for: id, in: context)
                        LocalHealthBoundary.upsertLink(walkID: id, hkWorkoutID: link?.hkWorkoutID ?? walk.hkWorkoutID,
                            averageHeartRate: link?.averageHeartRate ?? walk.averageHeartRate,
                            stepCount: link?.stepCount ?? walk.stepCount,
                            estimatedDistance: link?.estimatedDistance ?? walk.estimatedDistance, in: context)
                        walk.dogIDs = saved.dogIDs
                    } else { throw WatchImportIssue.inconsistentID }
                    insertEvents(walk, envelope: envelope, overrideDogIDs: nil,
                                 existingEventIDs: &existingEventIDs, existingExposureIDs: &existingExposureIDs,
                                 envelopeExposureKeys: envelopeExposureKeys, in: context)
                    if existingEventIDs.count > before {
                        localRows.first { $0.id == id }?.updatedAt = .now
                        walksByID[id]?.updatedAt = .now
                        importedWalkIDs.append(id)
                    }
                    continue
                case .timeOverlap(let id, _):
                    if !forceImportTimeOverlaps && !(merging && walksByID[id]?.source == .collar) {
                        if merging { throw WatchImportIssue.overlapping }
                        continue
                    }
                }
            }
            if let upgrade {
                // Preserve the existing record's edits, photos, trips and local health links.
                upgradedIDs[walk.id] = upgrade.id
                walk.id = upgrade.id
            }

            let dogIDs = (overrideDogIDs?.isEmpty == false ? overrideDogIDs! : walk.dogIDs)
            var savedPhotoCount = 0
            if walk.source != .healthKit, let b64s = walk.inlinePhotosBase64, !b64s.isEmpty {
                let assetIDs = walk.photoAssetIDs ?? []
                for (idx, encoded) in b64s.enumerated() {
                    if let photoData = Data(base64Encoded: encoded) {
                        context.insert(MediaPhotoEntity(
                            ownerKind: MediaPhotoEntity.walkOwnerKind,
                            ownerID: walk.id,
                            sortOrder: idx,
                            assetID: assetIDs.indices.contains(idx) ? assetIDs[idx] : nil,
                            imageData: photoData
                        ))
                        savedPhotoCount += 1
                    }
                }
            }

            if let insertedWalk = insertWalkRecord(
                walk,
                photoCount: savedPhotoCount,
                upgrade: upgrade,
                envelope: envelope,
                overrideDogIDs: overrideDogIDs,
                overrideWalkerID: overrideWalker?.id,
                overrideWalkerName: overrideWalker?.name,
                existingEventIDs: &existingEventIDs,
                existingExposureIDs: &existingExposureIDs,
                envelopeExposureKeys: envelopeExposureKeys,
                in: context
            ) {
                walksByID[insertedWalk.id] = insertedWalk
                if let evidence, insertedWalk.source == .watch {
                    LocalHealthBoundary.upsertLink(walkID: insertedWalk.id, helperFixes: evidence.received,
                                                   fusedFixes: evidence.used, in: context)
                }
            }

            fingerprints.append(ExistingWalkFingerprint(
                id: walk.id,
                hkWorkoutID: walk.hkWorkoutID,
                startDate: walk.startDate,
                endDate: walk.endDate,
                dogIDs: dogIDs,
                startCoordinate: walk.points.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) } ?? walk.bounds?.center
            ))
            importedWalkIDs.append(walk.id)
        }

        // 5. 独立事件 / 体重 / 旅行 / 社会化记录
        for ev in envelope.standaloneEvents where !existingEventIDs.contains(ev.id) {
            existingEventIDs.insert(ev.id)
            context.insert(WalkEventEntity(
                id: ev.id,
                walkID: nil,
                type: ev.type,
                timestamp: ev.timestamp,
                latitude: ev.latitude,
                longitude: ev.longitude,
                stoolScore: ev.stoolScore,
                dogID: envelope.eventOwner(ev, in: nil, overrideDogIDs: overrideDogIDs),
                socialItemID: ev.socialItemID,
                reaction: SocialReaction.recorded(for: ev.type, choice: ev.reaction),
                note: ev.note
            ))
        }

        let existingWeightIDs = Set((try context.fetch(FetchDescriptor<WeightEntryEntity>())).map(\.id))
        for w in envelope.weights where !existingWeightIDs.contains(w.id) {
            context.insert(WeightEntryEntity(id: w.id, dogID: w.dogID, date: w.date, kg: w.kg, note: w.note))
        }

        let existingTripIDs = Set((try context.fetch(FetchDescriptor<TripEntity>())).map(\.id))
        let existingTripEntryIDs = Set((try context.fetch(FetchDescriptor<TripEntryEntity>())).map(\.id))
        for t in envelope.trips where !existingTripIDs.contains(t.id) {
            context.insert(TripEntity(
                id: t.id,
                title: t.title,
                startDate: t.startDate,
                endDate: t.endDate,
                city: t.city,
                coverAssetID: t.coverAssetID,
                note: t.note,
                walkIDs: t.walkIDs,
                updatedAt: t.updatedAt
            ))
            for wid in t.walkIDs {
                if let walk = walksByID[wid], walk.tripID == nil {
                    walk.tripID = t.id
                }
            }
            for entry in t.entries where !existingTripEntryIDs.contains(entry.id) {
                context.insert(TripEntryEntity(
                    id: entry.id,
                    tripID: t.id,
                    day: entry.day,
                    text: entry.text,
                    photoAssetIDs: entry.photoAssetIDs,
                    inlinePhotoDatas: []
                ))
                for (idx, encoded) in (entry.inlinePhotosBase64 ?? []).enumerated() {
                    if let photoData = Data(base64Encoded: encoded) {
                        context.insert(MediaPhotoEntity(
                            ownerKind: MediaPhotoEntity.tripEntryOwnerKind,
                            ownerID: entry.id,
                            sortOrder: idx,
                            assetID: entry.photoAssetIDs.indices.contains(idx) ? entry.photoAssetIDs[idx] : nil,
                            imageData: photoData
                        ))
                    }
                }
            }
        }

        for exp in envelope.socialExposures where !existingExposureIDs.contains(exp.id) {
            existingExposureIDs.insert(exp.id)
            context.insert(SocialExposureEntity(
                id: exp.id,
                dogID: exp.dogID,
                itemID: exp.itemID,
                date: exp.date,
                reaction: exp.reaction,
                walkID: exp.walkID.map { upgradedIDs[$0] ?? $0 },
                note: exp.note
            ))
        }

        try context.save()

        if restoreSettings, let backupSettings = envelope.settings {
            AppSettingsStore.shared.applyBackupSettings(backupSettings)
        }
        return importedWalkIDs
    }

    // MARK: - 内部共享助手（去重指纹、HealthKit/CloudKit 隔离路由与单张流式媒体落盘）

    /// iCloud 可能已先同步普通记录。仅从明确的全量备份补回整条缺失的本机关联。
    /// 预览和提交都校验同一条件，不读媒体，不改已有值，也不推断时间重叠的记录。
    private static func missingHealthLinkIDs(in envelope: DogWalkTransferEnvelope, context: ModelContext) throws -> Set<UUID> {
        guard envelope.isFullBackup == true else { return [] }
        let candidates = envelope.walks.filter {
            ($0.source == .watch || $0.source == .phone) && ($0.hkWorkoutID != nil || $0.averageHeartRate != nil || $0.stepCount != nil)
        }
        guard !candidates.isEmpty else { return [] }
        let existing = try context.fetch(FetchDescriptor<WalkEntity>())
        let ordinary = Dictionary(grouping: existing, by: \.id)
        let links = try context.fetch(FetchDescriptor<LocalHealthLinkEntity>())
        let local = try context.fetch(FetchDescriptor<LocalHealthWalkEntity>())
        let occupied = Set(links.map(\.walkID) + local.map(\.id))
        let usedWorkouts = Set(links.compactMap(\.hkWorkoutID) + local.compactMap(\.hkWorkoutID) + existing.compactMap(\.hkWorkoutID))
        let idCounts = Dictionary(grouping: envelope.walks.map(\.id), by: { $0 })
        let workoutCounts = Dictionary(grouping: envelope.walks.compactMap(\.hkWorkoutID), by: { $0 })
        var result = Set<UUID>()
        for walk in candidates {
            guard idCounts[walk.id]?.count == 1, !occupied.contains(walk.id),
                  let matches = ordinary[walk.id], matches.count == 1, let current = matches.first,
                  current.source == walk.source, current.hkWorkoutID == nil, current.averageHeartRate == nil,
                  Set(current.dogIDs) == Set(walk.dogIDs),
                  abs(current.startDate.timeIntervalSince(walk.startDate)) < 1,
                  abs(current.endDate.timeIntervalSince(walk.endDate)) < 1 else { continue }
            if let id = walk.hkWorkoutID, usedWorkouts.contains(id) || workoutCounts[id]?.count != 1 { continue }
            result.insert(walk.id)
        }
        return result
    }

    private static func buildExistingWalkFingerprints(in context: ModelContext) -> [ExistingWalkFingerprint] {
        let existingWalks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
        let linksByWalkID = LocalHealthBoundary.linksByWalkID(in: context)
        let localHealthWalks = (try? context.fetch(FetchDescriptor<LocalHealthWalkEntity>())) ?? []

        var fingerprints = existingWalks.map { walk in
            ExistingWalkFingerprint(
                id: walk.id,
                hkWorkoutID: linksByWalkID[walk.id]?.hkWorkoutID ?? walk.hkWorkoutID,
                startDate: walk.startDate,
                endDate: walk.endDate,
                dogIDs: walk.dogIDs,
                startCoordinate: walk.geoBounds?.center
            )
        }
        fingerprints.append(contentsOf: localHealthWalks.map { lw in
            ExistingWalkFingerprint(
                id: lw.id,
                hkWorkoutID: lw.hkWorkoutID,
                startDate: lw.startDate,
                endDate: lw.endDate,
                dogIDs: lw.dogIDs,
                startCoordinate: lw.geoBounds?.center
            )
        })
        return fingerprints
    }

    private static func computeImportCounts(envelope: DogWalkTransferEnvelope, context: ModelContext) -> (newCount: Int, dupCount: Int) {
        var fingerprints = buildExistingWalkFingerprints(in: context)
        var newCount = 0
        var dupCount = 0
        for candidate in envelope.walks {
            if DeduplicationEngine.findDuplicate(for: candidate, against: fingerprints, checkTimeOverlap: !envelope.isBackupArchive) != nil {
                dupCount += 1
            } else {
                newCount += 1
                fingerprints.append(ExistingWalkFingerprint(
                    id: candidate.id,
                    hkWorkoutID: candidate.hkWorkoutID,
                    startDate: candidate.startDate,
                    endDate: candidate.endDate,
                    dogIDs: candidate.dogIDs,
                    startCoordinate: candidate.points.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) } ?? candidate.bounds?.center
                ))
            }
        }
        return (newCount, dupCount)
    }

    @discardableResult
    private static func insertWalkRecord(
        _ walk: WalkRecordDTO,
        photoCount: Int,
        upgrade: WalkEntity? = nil,
        envelope: DogWalkTransferEnvelope,
        overrideDogIDs: [UUID]?,
        overrideWalkerID: UUID?,
        overrideWalkerName: String?,
        existingEventIDs: inout Set<UUID>,
        existingExposureIDs: inout Set<UUID>,
        envelopeExposureKeys: Set<String>,
        in context: ModelContext
    ) -> WalkEntity? {
        let dogIDs = (overrideDogIDs?.isEmpty == false ? overrideDogIDs! : walk.dogIDs)
        let walkerID = overrideWalkerID ?? walk.walkerID
        let walkerName = overrideWalkerName ?? walk.walkerName

        var insertedCloudWalk: WalkEntity? = nil

        if let entity = upgrade {
            let collarStart = entity.startDate
            let collarDuration = entity.activeSeconds
            entity.startDate = walk.startDate
            entity.endDate = walk.endDate
            entity.activeSeconds = walk.activeSeconds
            entity.distanceMeters = walk.distanceMeters
            entity.source = .watch
            entity.dogIDs = entity.dogIDs + dogIDs.filter { !entity.dogIDs.contains($0) }
            entity.updateRoute(walk.points)
            // The Watch4 file arrived first, before there was an owner track to use.
            let aligned = CollarRoute.aligned(entity.dogRoutePoints, collarStart: collarStart,
                                              ownerStart: walk.startDate)
            if CollarRoute.isLeftBehind(
                alignedDogPoints: aligned,
                activity: entity.dogActivity,
                dogDistanceMeters: entity.dogDistanceMeters ?? 0,
                collarDurationSeconds: collarDuration,
                owner: walk.points,
                ownerDistance: walk.distanceMeters
            ) {
                entity.clearCollarData()
            } else {
                var metrics = entity.dogActivity
                metrics?.collarOffsetSeconds = collarStart.timeIntervalSince(walk.startDate)
                let leash = metrics?.leashMeters ?? UserDefaults.standard.double(forKey: "collar.leashMeters")
                let corrected = CollarRoute.constrained(aligned, owner: walk.points, leash: leash)
                metrics?.leashMeters = leash
                metrics?.leashCorrections = corrected.adjusted
                entity.updateDogRoute(corrected.points)
                entity.dogActivity = metrics
            }
            if entity.placeName == nil, entity.placeEdited != true {
                entity.placeName = walk.placeName
                entity.placeEdited = walk.placeEdited
            }
            entity.cityName = entity.cityName ?? walk.cityName
            entity.note = entity.note ?? walk.note
            entity.updatedAt = .now
            insertedCloudWalk = entity
            if walk.averageHeartRate != nil || walk.hkWorkoutID != nil || walk.stepCount != nil {
                LocalHealthBoundary.upsertLink(walkID: entity.id, hkWorkoutID: walk.hkWorkoutID,
                                               averageHeartRate: walk.averageHeartRate, stepCount: walk.stepCount,
                                               estimatedDistance: walk.estimatedDistance, in: context)
            }
        } else if walk.source == .healthKit {
            // 严守 App Store Guideline 5.1.3(i)：Apple 健康补录记录绝不写入 CloudKit 同步库。
            let localWalk = LocalHealthWalkEntity(
                id: walk.id,
                startDate: walk.startDate,
                endDate: walk.endDate,
                activeSeconds: walk.activeSeconds,
                distanceMeters: walk.distanceMeters,
                averageHeartRate: walk.averageHeartRate,
                walkerID: walkerID,
                walkerName: walkerName,
                hkWorkoutID: walk.hkWorkoutID,
                dogIDs: dogIDs,
                placeName: walk.placeName,
                cityName: walk.cityName,
                note: walk.note,
                points: walk.points,
                updatedAt: walk.updatedAt
            )
            localWalk.stepCount = walk.stepCount
            localWalk.estimatedDistance = walk.estimatedDistance
            context.insert(localWalk)
        } else {
            // 同步库 WalkEntity 严禁保存 HealthKit 读取的人端心率与体能训练 UUID；相关字段单独存入本机健康库。
            let entity = WalkEntity(
                id: walk.id,
                startDate: walk.startDate,
                endDate: walk.endDate,
                activeSeconds: walk.activeSeconds,
                distanceMeters: walk.distanceMeters,
                averageHeartRate: nil,
                source: walk.source,
                walkerID: walkerID,
                walkerName: walkerName,
                hkWorkoutID: nil,
                dogIDs: dogIDs,
                tripID: walk.tripID,
                placeName: walk.placeName,
                cityName: walk.cityName,
                note: walk.note,
                photoAssetIDs: walk.photoAssetIDs ?? [],
                inlinePhotoDatas: [],
                points: walk.points,
                dogPoints: walk.dogPoints,
                dogDistanceMeters: walk.dogDistanceMeters,
                dogActivity: walk.dogActivity,
                collarSessionID: walk.collarSessionID,
                updatedAt: walk.updatedAt
            )
            entity.placeEdited = walk.placeEdited
            entity.photoCount = photoCount
            context.insert(entity)
            insertedCloudWalk = entity

            if walk.averageHeartRate != nil || walk.hkWorkoutID != nil || walk.stepCount != nil {
                LocalHealthBoundary.upsertLink(
                    walkID: walk.id,
                    hkWorkoutID: walk.hkWorkoutID,
                    averageHeartRate: walk.averageHeartRate,
                    stepCount: walk.stepCount, estimatedDistance: walk.estimatedDistance,
                    in: context
                )
            }
        }

        insertEvents(walk, envelope: envelope, overrideDogIDs: overrideDogIDs,
                     existingEventIDs: &existingEventIDs, existingExposureIDs: &existingExposureIDs,
                     envelopeExposureKeys: envelopeExposureKeys, in: context)
        return insertedCloudWalk
    }

    private static func insertEvents(_ walk: WalkRecordDTO, envelope: DogWalkTransferEnvelope,
                                     overrideDogIDs: [UUID]?, existingEventIDs: inout Set<UUID>,
                                     existingExposureIDs: inout Set<UUID>, envelopeExposureKeys: Set<String>,
                                     in context: ModelContext) {
        for ev in walk.events where !existingEventIDs.contains(ev.id) {
            existingEventIDs.insert(ev.id)
            let resolvedDogID = envelope.eventOwner(ev, in: walk, overrideDogIDs: overrideDogIDs)
            context.insert(WalkEventEntity(
                id: ev.id,
                walkID: walk.id,
                type: ev.type,
                timestamp: ev.timestamp,
                latitude: ev.latitude,
                longitude: ev.longitude,
                stoolScore: ev.stoolScore,
                dogID: resolvedDogID,
                socialItemID: ev.socialItemID,
                reaction: SocialReaction.recorded(for: ev.type, choice: ev.reaction),
                note: ev.note
            ))

            if !envelope.isBackupArchive, ev.type == .social, let itemID = ev.socialItemID, let targetDogID = resolvedDogID {
                let dedupKey = "\(walk.id.uuidString)|\(targetDogID.uuidString)|\(itemID.uuidString)|\(Int(ev.timestamp.timeIntervalSince1970))"
                if !envelopeExposureKeys.contains(dedupKey), !existingExposureIDs.contains(ev.id) {
                    let exp = SocialExposureEntity(
                        id: ev.id,
                        dogID: targetDogID,
                        itemID: itemID,
                        date: ev.timestamp,
                        reaction: ev.reaction ?? .pending,
                        walkID: walk.id,
                        note: ev.note
                    )
                    existingExposureIDs.insert(exp.id)
                    context.insert(exp)
                }
            }
        }
    }

    private static func resolveAvatarData(for dog: DogProfileDTO, reader: StreamingBackupArchiveReader?) throws -> Data? {
        if let path = dog.avatarMediaPath, let reader {
            return try reader.readMediaEntry(path: path)
        }
        return dog.avatarDataBase64.flatMap { Data(base64Encoded: $0) }
    }

    /// 逐张读取并立即落盘至独立 `MediaPhotoEntity`（单条 `@Attribute(.externalStorage)`），每张完成后销毁短生命周期上下文以释放内存。
    private static func streamPersistPhotos(
        ownerKind: String,
        ownerID: UUID,
        assetIDs: [String],
        paths: [String],
        base64List: [String],
        reader: StreamingBackupArchiveReader?,
        container: ModelContainer,
        onPhotoSaved: (Int, Int) async -> Void
    ) async throws -> (savedCount: Int, cancelled: Bool) {
        var savedCount = 0

        if !paths.isEmpty, let reader {
            for (idx, path) in paths.enumerated() {
                if Task.isCancelled { return (savedCount, true) }
                try autoreleasepool {
                    let photoData = try reader.readMediaEntry(path: path)
                    let pCtx = ModelContext(container)
                    pCtx.autosaveEnabled = false
                    pCtx.insert(MediaPhotoEntity(
                        ownerKind: ownerKind,
                        ownerID: ownerID,
                        sortOrder: idx,
                        assetID: assetIDs.indices.contains(idx) ? assetIDs[idx] : nil,
                        imageData: photoData
                    ))
                    try pCtx.save()
                }
                savedCount += 1
                await onPhotoSaved(idx, paths.count)
            }
            return (savedCount, false)
        }

        if !base64List.isEmpty {
            for (idx, encoded) in base64List.enumerated() {
                if Task.isCancelled { return (savedCount, true) }
                let wrote: Bool = try autoreleasepool {
                    guard let photoData = Data(base64Encoded: encoded) else { return false }
                    let pCtx = ModelContext(container)
                    pCtx.autosaveEnabled = false
                    pCtx.insert(MediaPhotoEntity(
                        ownerKind: ownerKind,
                        ownerID: ownerID,
                        sortOrder: idx,
                        assetID: assetIDs.indices.contains(idx) ? assetIDs[idx] : nil,
                        imageData: photoData
                    ))
                    try pCtx.save()
                    return true
                }
                if wrote { savedCount += 1 }
                await onPhotoSaved(idx, base64List.count)
            }
        }
        return (savedCount, false)
    }
}
