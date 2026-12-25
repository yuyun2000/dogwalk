import DogWalkCore
import Foundation
import Observation
import OSLog
import SwiftData

/// 后台文件 I/O 执行器：配合 `NSFileCoordinator` 在后台完成原子增量写出、历史孤儿/禁用文件清理与安全收件箱扫描，彻底解放主线程。
private struct AgentExportSnapshot: Sendable {
    let privacy: AgentPrivacySettings
    let uiLayout: AgentUILayoutSpec
    let dogs: [DogProfileDTO]
    let walks: [WalkRecordDTO]
    let allEvents: [WalkEventDTO]
    let trips: [TripDTO]
    let weights: [WeightEntryDTO]
    let socialItems: [SocialItemDTO]
    let socialExposures: [SocialExposureDTO]
}

private struct InboxScanResult: Sendable {
    let proposals: [AgentInboxProposal]
    let fileByProposalID: [UUID: String]
    let malformedFilenames: [String]
}

private struct ExportSyncOutcome: Sendable {
    let refreshedBookmark: Data?
    let inbox: InboxScanResult
}

private actor AgentExportWorker {
    private static let maxInboxFileBytes = 256 * 1024

    func resolveBookmark(_ data: Data) -> (url: URL, refreshed: Data?)? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        var refreshed: Data? = nil
        if isStale {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        return (url, refreshed)
    }

    func sync(bookmarkData: Data, snapshot: AgentExportSnapshot) throws -> ExportSyncOutcome {
        guard let resolved = resolveBookmark(bookmarkData) else {
            throw NSError(domain: "DogWalkAgentExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "尚未授权 Agent 同步文件夹，请重新选择目录。"])
        }
        let rootURL = resolved.url
        let accessed = rootURL.startAccessingSecurityScopedResource()
        defer { if accessed { rootURL.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var innerError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: rootURL, options: [], error: &coordinatorError) { coordinatedRoot in
            do {
                try self.writeDirectory(rootURL: coordinatedRoot, snapshot: snapshot)
            } catch {
                innerError = error
            }
        }
        if let err = coordinatorError ?? innerError {
            throw err
        }

        let inbox = scanInbox(rootURL: rootURL)
        return ExportSyncOutcome(refreshedBookmark: resolved.refreshed, inbox: inbox)
    }

    func scanInbox(bookmarkData: Data) -> (refreshed: Data?, result: InboxScanResult)? {
        guard let resolved = resolveBookmark(bookmarkData) else { return nil }
        let rootURL = resolved.url
        let accessed = rootURL.startAccessingSecurityScopedResource()
        defer { if accessed { rootURL.stopAccessingSecurityScopedResource() } }
        return (resolved.refreshed, scanInbox(rootURL: rootURL))
    }

    func deleteInboxFile(bookmarkData: Data, filename: String) throws {
        guard let resolved = resolveBookmark(bookmarkData) else { return }
        let rootURL = resolved.url
        let accessed = rootURL.startAccessingSecurityScopedResource()
        defer { if accessed { rootURL.stopAccessingSecurityScopedResource() } }

        let safeName = (filename as NSString).lastPathComponent
        guard !safeName.isEmpty, safeName == filename else { return }
        let target = rootURL.appendingPathComponent("inbox", isDirectory: true).appendingPathComponent(safeName)
        var coordErr: NSError?
        var removeErr: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forDeleting, error: &coordErr) { url in
            if FileManager.default.fileExists(atPath: url.path) {
                do { try FileManager.default.removeItem(at: url) } catch { removeErr = error }
            }
        }
        if let err = coordErr ?? removeErr { throw err }
    }

    private func writeDirectory(rootURL: URL, snapshot: AgentExportSnapshot) throws {
        let fm = FileManager.default
        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: true)
        let privacy = snapshot.privacy
        let effectiveMode = PrivacyRedactor.effectiveMode(for: privacy)

        let walksRoot = rootURL.appendingPathComponent("walks", isDirectory: true)
        let tripsRoot = rootURL.appendingPathComponent("trips", isDirectory: true)
        let statsRoot = rootURL.appendingPathComponent("stats", isDirectory: true)
        let inboxRoot = rootURL.appendingPathComponent("inbox", isDirectory: true)

        try fm.createDirectory(at: walksRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: tripsRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: statsRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: inboxRoot, withIntermediateDirectories: true)

        let dogNamesByID = Dictionary(snapshot.dogs.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let socialTitlesByID = Dictionary(snapshot.socialItems.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })

        var indexEntries: [AgentIndexEntry] = []
        var redactedWalkDTOs: [WalkRecordDTO] = []
        var expectedWalkFiles = Set<String>()

        for walk in snapshot.walks {
            let redacted = PrivacyRedactor.redact(walk: walk, settings: privacy)
            redactedWalkDTOs.append(redacted)

            let ym = ChineseFormat.yearMonthPath(walk.startDate)
            let dir = walksRoot.appendingPathComponent(ym, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            let base = walk.id.uuidString
            let jsonRel = "walks/\(ym)/\(base).json"
            let mdRel = "walks/\(ym)/\(base).md"
            var gpxRel: String? = nil

            expectedWalkFiles.insert(jsonRel)
            expectedWalkFiles.insert(mdRel)

            try writeIfChanged(try encoder.encode(redacted), to: rootURL.appendingPathComponent(jsonRel))
            let md = PrivacyRedactor.renderWalkMarkdown(
                walk: redacted,
                dogNamesByID: dogNamesByID,
                socialTitlesByID: socialTitlesByID
            )
            try writeIfChanged(Data(md.utf8), to: rootURL.appendingPathComponent(mdRel))

            if privacy.includeRoutes, effectiveMode != .placeNameOnly, !redacted.points.isEmpty {
                let rel = "walks/\(ym)/\(base).gpx"
                expectedWalkFiles.insert(rel)
                let gpx = GPXCodec.exportGPX(for: redacted, includeSummary: false)
                try writeIfChanged(Data(gpx.utf8), to: rootURL.appendingPathComponent(rel))
                gpxRel = rel
            }

            indexEntries.append(AgentIndexEntry(
                walkID: redacted.id,
                startDate: redacted.startDate,
                activeSeconds: redacted.activeSeconds,
                distanceMeters: redacted.distanceMeters,
                placeName: redacted.placeName,
                cityName: redacted.cityName,
                walkerName: redacted.walkerName,
                dogIDs: redacted.dogIDs,
                jsonPath: jsonRel,
                markdownPath: mdRel,
                gpxPath: gpxRel,
                updatedAt: redacted.updatedAt
            ))
        }

        // 清理 walks/ 下不再需要的孤儿文件（包含已删除记录及关闭轨迹/切入仅地点名模式后的残留 .gpx）
        pruneOrphanFiles(in: walksRoot, relativePrefix: "walks", expectedRelativePaths: expectedWalkFiles)

        try writeIfChanged(try encoder.encode(snapshot.dogs), to: rootURL.appendingPathComponent("dogs.json"))

        // 地点聚类：仅地点名/降级模式按地名聚类无经纬度；家半径模式剥离落入家区域的环形质心
        let rawPlaces: [PlaceCluster]
        if effectiveMode == .placeNameOnly {
            rawPlaces = PlaceClusterEngine.clusterByNameOnly(walks: redactedWalkDTOs)
        } else {
            rawPlaces = PrivacyRedactor.redact(places: PlaceClusterEngine.cluster(walks: redactedWalkDTOs), settings: privacy)
        }
        try writeIfChanged(try encoder.encode(rawPlaces), to: rootURL.appendingPathComponent("places.json"))

        let dailyStats = buildDailyStats(walks: redactedWalkDTOs, allEvents: snapshot.allEvents, includePotty: privacy.includePottyEvents)
        try writeIfChanged(try encoder.encode(dailyStats), to: statsRoot.appendingPathComponent("daily.json"))

        // 旅行日记（.json + .md；关闭类别时显式清空历史文件）
        var expectedTripFiles = Set<String>()
        if privacy.includeTrips {
            for original in snapshot.trips {
                let trip = PrivacyRedactor.redact(trip: original)
                let jsonRel = "trips/\(trip.id.uuidString).json"
                let mdRel = "trips/\(trip.id.uuidString).md"
                expectedTripFiles.insert(jsonRel)
                expectedTripFiles.insert(mdRel)
                try writeIfChanged(try encoder.encode(trip), to: rootURL.appendingPathComponent(jsonRel))
                let md = PrivacyRedactor.renderTripMarkdown(trip: trip)
                try writeIfChanged(Data(md.utf8), to: rootURL.appendingPathComponent(mdRel))
            }
        }
        pruneOrphanFiles(in: tripsRoot, relativePrefix: "trips", expectedRelativePaths: expectedTripFiles)

        // 体重记录（关闭类别时显式删除旧文件）
        let weightsURL = rootURL.appendingPathComponent("weights.json")
        if privacy.includeWeights {
            try writeIfChanged(try encoder.encode(snapshot.weights), to: weightsURL)
        } else if fm.fileExists(atPath: weightsURL.path) {
            try? fm.removeItem(at: weightsURL)
        }

        // 社会化记录（按日期倒序导出；关闭类别时显式删除旧文件）
        let socialURL = rootURL.appendingPathComponent("socialization.json")
        if privacy.includeSocialization {
            struct SocialPayload: Codable {
                let items: [SocialItemDTO]
                let exposures: [SocialExposureDTO]
            }
            let sortedExposures = snapshot.socialExposures.sorted { $0.date > $1.date }
            let payload = SocialPayload(items: snapshot.socialItems, exposures: sortedExposures)
            try writeIfChanged(try encoder.encode(payload), to: socialURL)
        } else if fm.fileExists(atPath: socialURL.path) {
            try? fm.removeItem(at: socialURL)
        }

        let index = AgentIndex(walks: indexEntries)
        try encoder.encode(index).write(to: rootURL.appendingPathComponent("index.json"), options: .atomic)

        var categories: [String] = ["walks", "dogs", "places", "daily_stats"]
        if privacy.includeRoutes && effectiveMode != .placeNameOnly { categories.append("routes_gpx") }
        if privacy.includePottyEvents { categories.append("potty_events") }
        if privacy.includeWeights { categories.append("weights") }
        if privacy.includeSocialization { categories.append("socialization") }
        if privacy.includeTrips { categories.append("trips") }

        let manifest = AgentManifest(
            privacyMode: privacy.mode,
            effectivePrivacyMode: effectiveMode,
            homeRedactionRadiusMeters: effectiveMode == .homeRadius ? privacy.homeRadiusMeters : nil,
            includedCategories: categories,
            walkCount: snapshot.walks.count,
            dogCount: snapshot.dogs.count
        )
        try encoder.encode(manifest).write(to: rootURL.appendingPathComponent("manifest.json"), options: .atomic)
        try writeIfChanged(try encoder.encode(snapshot.uiLayout.sanitized()), to: rootURL.appendingPathComponent("ui_layout.json"))
        try writeIfChanged(Data(PrivacyRedactor.renderLLMsGuide().utf8), to: rootURL.appendingPathComponent("llms.txt"))
    }

    /// 真正增量写出：仅当目标文件不存在或内容有变化时才落盘，减少 iCloud Drive / SMB 抖动。
    private func writeIfChanged(_ data: Data, to url: URL) throws {
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        try data.write(to: url, options: .atomic)
    }

    private func pruneOrphanFiles(in directory: URL, relativePrefix: String, expectedRelativePaths: Set<String>) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let basePath = directory.standardizedFileURL.path
        var filesToRemove: [URL] = []
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let full = fileURL.standardizedFileURL.path
            guard full.hasPrefix(basePath) else { continue }
            let suffix = String(full.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let rel = "\(relativePrefix)/\(suffix)"
            if !expectedRelativePaths.contains(rel) {
                filesToRemove.append(fileURL)
            }
        }
        for url in filesToRemove {
            try? fm.removeItem(at: url)
        }
    }

    private func scanInbox(rootURL: URL) -> InboxScanResult {
        let fm = FileManager.default
        let inboxURL = rootURL.appendingPathComponent("inbox", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(
            at: inboxURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return InboxScanResult(proposals: [], fileByProposalID: [:], malformedFilenames: [])
        }

        let decoder = DogWalkJSON.makeDecoder()
        var proposals: [AgentInboxProposal] = []
        var fileMap: [UUID: String] = [:]
        var malformed: [String] = []

        for url in files where url.pathExtension.lowercased() == "json" {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true || values?.isRegularFile != true {
                malformed.append(url.lastPathComponent)
                continue
            }
            if let size = values?.fileSize, size > Self.maxInboxFileBytes {
                malformed.append(url.lastPathComponent)
                continue
            }
            guard let data = try? Data(contentsOf: url), data.count <= Self.maxInboxFileBytes else {
                malformed.append(url.lastPathComponent)
                continue
            }
            if let decoded = try? decoder.decode(AgentInboxProposal.self, from: data) {
                proposals.append(decoded)
                fileMap[decoded.id] = url.lastPathComponent
            } else {
                malformed.append(url.lastPathComponent)
            }
        }

        proposals.sort { $0.createdAt > $1.createdAt }
        return InboxScanResult(proposals: proposals, fileByProposalID: fileMap, malformedFilenames: malformed)
    }

    private func buildDailyStats(walks: [WalkRecordDTO], allEvents: [WalkEventDTO], includePotty: Bool) -> [AgentDailyStat] {
        var map: [String: AgentDailyStat] = [:]
        for walk in walks {
            let key = ChineseFormat.dayKey(walk.startDate)
            var stat = map[key] ?? AgentDailyStat(dayKey: key, walkCount: 0, totalActiveSeconds: 0, totalDistanceMeters: 0, peeCount: 0, poopCount: 0)
            stat.walkCount += 1
            stat.totalActiveSeconds += walk.activeSeconds
            stat.totalDistanceMeters += walk.distanceMeters
            map[key] = stat
        }
        if includePotty {
            for ev in allEvents where ev.type == .pee || ev.type == .poop {
                let key = ChineseFormat.dayKey(ev.timestamp)
                var stat = map[key] ?? AgentDailyStat(dayKey: key, walkCount: 0, totalActiveSeconds: 0, totalDistanceMeters: 0, peeCount: 0, poopCount: 0)
                if ev.type == .pee { stat.peeCount += 1 }
                if ev.type == .poop { stat.poopCount += 1 }
                map[key] = stat
            }
        }
        return map.values.sorted { $0.dayKey > $1.dayKey }
    }
}

@MainActor
@Observable
final class AgentExportService {
    static let shared = AgentExportService()

    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "AgentExport")
    private let worker = AgentExportWorker()
    private var proposalFilenameMap: [UUID: String] = [:]
    private var debounceTask: Task<Void, Never>?

    var pendingProposals: [AgentInboxProposal] = []
    var malformedInboxFilenames: [String] = []
    var lastSyncError: String?
    var lastAutoAppliedNotice: String?
    var isSyncing = false

    func saveFolderSelection(url: URL, settings: AppSettingsStore) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        settings.agentFolderBookmark = bookmark
        settings.agentFolderName = url.lastPathComponent
        settings.agentSyncEnabled = true
        lastSyncError = nil
    }

    /// 防抖后台同步（用于高频数据变动与开关切换，绝不卡顿主线程）。
    func scheduleSync(context: ModelContext, settings: AppSettingsStore, delayMs: UInt64 = 450) {
        guard settings.agentSyncEnabled else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.syncNow(context: context, settings: settings)
        }
    }

    /// 立即在主线程拍取一致 DTO 快照并派发给后台 Worker 原子增量写出与清理孤儿文件。
    func syncNow(context: ModelContext, settings: AppSettingsStore) {
        guard settings.agentSyncEnabled else { return }
        guard let bookmark = settings.agentFolderBookmark else {
            lastSyncError = "尚未授权 Agent 同步文件夹，请重新选择目录。"
            return
        }

        // 主线程严格 fetch 快照；若数据库读取失败直接中止，绝不用空数组覆盖磁盘导出目录！
        let snapshot: AgentExportSnapshot
        do {
            let dogs = try context.fetch(FetchDescriptor<DogEntity>())
            let walks = try context.fetch(FetchDescriptor<WalkEntity>())
                .sorted { $0.startDate > $1.startDate }
            let allEvents = try context.fetch(FetchDescriptor<WalkEventEntity>())
            let trips = try context.fetch(FetchDescriptor<TripEntity>())
            let tripEntries = try context.fetch(FetchDescriptor<TripEntryEntity>())
            let weights = try context.fetch(FetchDescriptor<WeightEntryEntity>())
                .sorted { $0.date > $1.date }
            let socialItems = try context.fetch(FetchDescriptor<SocialItemEntity>())
            let socialExposures = try context.fetch(FetchDescriptor<SocialExposureEntity>())

            let eventsByWalkID = Dictionary(grouping: allEvents.compactMap { $0.walkID != nil ? $0.toDTO() : nil }, by: { $0.walkID! })
            let entriesByTrip = Dictionary(grouping: tripEntries, by: \.tripID)

            snapshot = AgentExportSnapshot(
                privacy: settings.effectiveAgentPrivacy,
                uiLayout: settings.uiLayout.sanitized(),
                dogs: dogs.map { $0.toDTO() },
                walks: walks.map { $0.toDTO(events: eventsByWalkID[$0.id] ?? []) },
                allEvents: allEvents.map { $0.toDTO() },
                trips: trips.map { $0.toDTO(entries: (entriesByTrip[$0.id] ?? []).map { $0.toDTO() }) },
                weights: weights.map { $0.toDTO() },
                socialItems: socialItems.map { $0.toDTO() },
                socialExposures: socialExposures.map { $0.toDTO() }
            )
        } catch {
            logger.error("Agent export fetch aborted: \(error.localizedDescription, privacy: .public)")
            lastSyncError = "读取本地数据库失败，已中止导出以保护现有同步文件：\(error.localizedDescription)"
            return
        }

        isSyncing = true
        Task {
            defer { self.isSyncing = false }
            do {
                let outcome = try await self.worker.sync(bookmarkData: bookmark, snapshot: snapshot)
                if let refreshed = outcome.refreshedBookmark {
                    settings.agentFolderBookmark = refreshed
                }
                self.pendingProposals = outcome.inbox.proposals
                self.proposalFilenameMap = outcome.inbox.fileByProposalID
                self.malformedInboxFilenames = outcome.inbox.malformedFilenames
                settings.agentLastSyncDate = .now
                self.lastSyncError = nil
                await self.autoApplyUILayoutIfAuthorized(settings: settings, context: context)
            } catch {
                self.logger.error("Agent export write failed: \(error.localizedDescription, privacy: .public)")
                self.lastSyncError = "Agent 目录写出失败：\(error.localizedDescription)"
            }
        }
    }

    func refreshInbox(settings: AppSettingsStore, context: ModelContext? = nil) {
        guard settings.agentSyncEnabled, let bookmark = settings.agentFolderBookmark else {
            pendingProposals = []
            malformedInboxFilenames = []
            proposalFilenameMap = [:]
            return
        }
        Task {
            guard let scanned = await self.worker.scanInbox(bookmarkData: bookmark) else {
                self.pendingProposals = []
                self.malformedInboxFilenames = []
                return
            }
            if let refreshed = scanned.refreshed {
                settings.agentFolderBookmark = refreshed
            }
            self.pendingProposals = scanned.result.proposals
            self.proposalFilenameMap = scanned.result.fileByProposalID
            self.malformedInboxFilenames = scanned.result.malformedFilenames
            await self.autoApplyUILayoutIfAuthorized(settings: settings, context: context)
        }
    }

    /// 当用户主动授予 Agent「最高权限托管（fullAuto）」时，自动应用收件箱中最新一条有效 `uiLayout` 设计并保存回滚快照。
    private func autoApplyUILayoutIfAuthorized(settings: AppSettingsStore, context: ModelContext?) async {
        guard settings.agentUIAuthority == .fullAuto,
              let bookmark = settings.agentFolderBookmark else { return }
        let uiProposals = pendingProposals.filter { $0.kind == .uiLayout && $0.uiLayout != nil }
        guard let newest = uiProposals.first, let proposedLayout = newest.uiLayout else { return }

        settings.applyAgentLayout(proposedLayout, designer: newest.proposedBy)
        WalkSessionManager.shared.syncDogsCatalogToWatch()
        let themeLabel = settings.uiLayout.themeTokens?.customThemeName ?? settings.uiLayout.theme.displayName
        lastAutoAppliedNotice = "已自动应用来自「\(newest.proposedBy)」的界面设计（\(themeLabel)），可在主题页一键撤销。"
        WalkSessionManager.shared.statusBanner = lastAutoAppliedNotice

        // 清理已消费的 uiLayout 提案文件并刷新剩余收件箱
        for p in uiProposals {
            if let filename = proposalFilenameMap[p.id] {
                try? await worker.deleteInboxFile(bookmarkData: bookmark, filename: filename)
                proposalFilenameMap.removeValue(forKey: p.id)
            }
        }
        pendingProposals.removeAll { $0.kind == .uiLayout }
        if let context {
            scheduleSync(context: context, settings: settings, delayMs: 250)
        }
    }

    /// 严格校验值域与引用存在性，入库成功后再删除 inbox 文件；校验失败直接反馈错误不静默丢弃。
    @discardableResult
    func acceptProposal(_ proposal: AgentInboxProposal, context: ModelContext, settings: AppSettingsStore) -> String? {
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let dogIDs = Set(dogs.map(\.id))

        switch proposal.kind {
        case .walkEvent:
            if let score = proposal.stoolScore, !(1...7).contains(score) {
                return "无效的便便性状评分（须为 1–7）。"
            }
            let targetDogID = proposal.dogID ?? settings.selectedDogID ?? dogs.first?.id
            if let targetDogID, !dogIDs.contains(targetDogID) {
                return "提案指定的狗狗档案不存在。"
            }
            if let wid = proposal.walkID {
                let walks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
                guard walks.contains(where: { $0.id == wid }) else {
                    return "提案关联的遛狗记录不存在。"
                }
            }
            let ev = WalkEventEntity(
                walkID: proposal.walkID,
                type: proposal.eventType ?? .note,
                timestamp: proposal.timestamp,
                stoolScore: proposal.stoolScore,
                dogID: targetDogID,
                note: proposal.text
            )
            context.insert(ev)

        case .weight:
            guard let kg = proposal.weightKg, kg.isFinite, kg > 0, kg <= 150 else {
                return "无效的体重数值（须在 0.1–150 kg 之间）。"
            }
            guard let targetDogID = proposal.dogID ?? settings.selectedDogID ?? dogs.first?.id,
                  dogIDs.contains(targetDogID) else {
                return "请先创建或指定有效的狗狗档案后再采纳体重提案。"
            }
            context.insert(WeightEntryEntity(dogID: targetDogID, date: proposal.timestamp, kg: kg, note: proposal.text))

        case .tripNote:
            guard let tripID = proposal.tripID, let text = proposal.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return "旅行日记提案缺少有效的旅行 ID 或正文内容。"
            }
            let trips = (try? context.fetch(FetchDescriptor<TripEntity>())) ?? []
            guard let trip = trips.first(where: { $0.id == tripID }) else {
                return "提案关联的旅行日记不存在。"
            }
            context.insert(TripEntryEntity(tripID: tripID, day: proposal.timestamp, text: text))
            trip.updatedAt = .now

        case .walkNote:
            guard let walkID = proposal.walkID, let text = proposal.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return "遛狗备注提案缺少记录 ID 或内容。"
            }
            let walks = (try? context.fetch(FetchDescriptor<WalkEntity>())) ?? []
            guard let walk = walks.first(where: { $0.id == walkID }) else {
                return "提案关联的遛狗记录不存在。"
            }
            walk.note = [walk.note, text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
            walk.updatedAt = .now

        case .uiLayout:
            guard settings.agentUIAuthority != .readOnly else {
                return "当前 Agent 界面权限为「仅读数据」，请先在主题或 Agent 设置中开启界面定制权限。"
            }
            guard let proposedLayout = proposal.uiLayout else {
                return "界面编排提案缺少有效的布局配置。"
            }
            settings.applyAgentLayout(proposedLayout, designer: proposal.proposedBy)
            WalkSessionManager.shared.syncDogsCatalogToWatch()
        }

        guard PersistenceHelper.save(context) else {
            return "本地数据库保存失败，提案未被移除，请稍后重试。"
        }

        if let bookmark = settings.agentFolderBookmark, let filename = proposalFilenameMap[proposal.id] {
            Task {
                try? await self.worker.deleteInboxFile(bookmarkData: bookmark, filename: filename)
                self.syncNow(context: context, settings: settings)
            }
        } else {
            syncNow(context: context, settings: settings)
        }
        return nil
    }

    func rejectProposal(_ proposal: AgentInboxProposal, settings: AppSettingsStore) {
        guard let bookmark = settings.agentFolderBookmark, let filename = proposalFilenameMap[proposal.id] else {
            pendingProposals.removeAll { $0.id == proposal.id }
            return
        }
        Task {
            try? await self.worker.deleteInboxFile(bookmarkData: bookmark, filename: filename)
            self.refreshInbox(settings: settings)
        }
    }

    func deleteMalformedInboxFile(_ filename: String, settings: AppSettingsStore) {
        guard let bookmark = settings.agentFolderBookmark else { return }
        Task {
            try? await self.worker.deleteInboxFile(bookmarkData: bookmark, filename: filename)
            self.refreshInbox(settings: settings)
        }
    }
}
