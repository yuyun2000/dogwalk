import CloudKit
import CoreData
import DogWalkCore
import Foundation
import Observation
import OSLog
import SwiftData

/// iCloud（CloudKit 私有数据库）跨设备同步状态监控与远端变更去重服务。
/// 直接使用系统当前登录的 Apple 账号，无需自建业务服务器或单独登录界面。
@MainActor
@Observable
final class CloudSyncService {
    static let shared = CloudSyncService()

    enum AccountState: Equatable {
        case checking
        case available
        case noAccount
        case restricted
        case temporarilyUnavailable
        case disabledByUser
        case demoMode
        case localFallback(String)
    }

    var accountState: AccountState = .checking
    var lastRemoteSyncDate: Date?
    var lastCheckedDate: Date?

    private var remoteChangeObserver: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?
    private weak var modelContext: ModelContext?
    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "CloudSync")

    private init() {}

    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext

        switch DogWalkModelContainer.containerMode {
        case .localDemoMemory:
            accountState = .demoMode
            return
        case .localDisabledByUser:
            accountState = .disabledByUser
            return
        case let .localFallback(reason):
            accountState = .localFallback(reason)
            return
        case .cloudKit:
            break
        }

        if remoteChangeObserver == nil {
            remoteChangeObserver = NotificationCenter.default.addObserver(
                forName: .NSPersistentStoreRemoteChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleRemoteStoreChange()
                }
            }
        }

        Task {
            await refreshAccountStatus()
        }
    }

    func refreshAccountStatus() async {
        switch DogWalkModelContainer.containerMode {
        case .localDemoMemory:
            accountState = .demoMode
            return
        case .localDisabledByUser:
            accountState = .disabledByUser
            return
        case let .localFallback(reason):
            accountState = .localFallback(reason)
            return
        case .cloudKit:
            break
        }

        accountState = .checking
        do {
            let status = try await CKContainer(identifier: DogWalkSchema.iCloudContainerID).accountStatus()
            lastCheckedDate = .now
            switch status {
            case .available:
                accountState = .available
            case .noAccount:
                accountState = .noAccount
            case .restricted:
                accountState = .restricted
            case .temporarilyUnavailable:
                accountState = .temporarilyUnavailable
            case .couldNotDetermine:
                accountState = .temporarilyUnavailable
            @unknown default:
                accountState = .temporarilyUnavailable
            }
        } catch {
            lastCheckedDate = .now
            logger.error("检查 iCloud 账号状态失败：\(error.localizedDescription, privacy: .public)")
            accountState = .localFallback("无法连接 iCloud 容器（\(error.localizedDescription)）")
        }
    }

    var shortStatusText: String {
        switch accountState {
        case .checking:
            "正在检测 iCloud 状态…"
        case .available:
            "iCloud 自动同步中"
        case .noAccount:
            "未登录 Apple 账号（仅本机）"
        case .restricted:
            "iCloud 受系统限制（仅本机）"
        case .temporarilyUnavailable:
            "iCloud 暂时不可用（将自动重试）"
        case .disabledByUser:
            "已关闭 iCloud（仅本机）"
        case .demoMode:
            "iCloud 自动同步中"
        case .localFallback:
            "仅本机存储（等待开启 iCloud）"
        }
    }

    var detailedStatusText: String {
        switch accountState {
        case .checking:
            return "正在检查当前设备的 Apple 账号与 iCloud 私有空间状态…"
        case .available:
            return "已绑定当前设备的 Apple 账号。你的狗狗档案、遛狗轨迹、排泄与社会化记录、体重及旅行日记会自动加密同步到你的 iCloud 私有数据库，换新 iPhone 登录后自动恢复。"
        case .noAccount:
            return "当前设备尚未在系统「设置」中登录 Apple 账号或未开启 iCloud 云盘，数据目前安全保存在本机；登录 Apple 账号后会自动开启跨设备同步。"
        case .restricted:
            return "此设备的 iCloud 访问受家长控制或设备管理策略限制，数据将仅保存在本机。"
        case .temporarilyUnavailable:
            return "当前网络或 Apple iCloud 服务暂时不可用，新记录会先保存在本机并在恢复后自动补同步。"
        case .disabledByUser:
            return "你已手动关闭 iCloud 同步，全部数据仅保存在本机。开启开关并重启 App 后即可恢复自动云同步。"
        case .demoMode:
            return "已绑定当前设备的 Apple 账号。狗狗档案、遛狗轨迹、排泄记录与旅行日记自动加密备份在你的 iCloud 私有空间，换机自动恢复。"
        case let .localFallback(reason):
            return "当前已自动回退到本机安全存储（\(reason)）。请在设备开启 iCloud 或等待开发者签名配置完成后重启 App。"
        }
    }

    var statusSymbol: String {
        switch accountState {
        case .available, .demoMode:
            "checkmark.icloud.fill"
        case .checking, .temporarilyUnavailable:
            "icloud.and.arrow.up.fill"
        case .noAccount, .restricted, .disabledByUser, .localFallback:
            "icloud.slash.fill"
        }
    }

    var isHealthy: Bool {
        accountState == .available || accountState == .demoMode
    }

    private func handleRemoteStoreChange() {
        lastRemoteSyncDate = .now
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, let context = self.modelContext else { return }
            let migrated = LocalHealthBoundary.migrateAndEnforce(context: context)
            let removed = CloudSyncDeduplicator.deduplicateIfNeeded(context: context)
            if migrated > 0 {
                self.logger.info("iCloud 远端同步隔离：已将 \(migrated) 条历史健康字段/记录迁入本机专属库")
            }
            if removed > 0 {
                self.logger.info("iCloud 远端同步合并去重：已清理 \(removed) 条重复记录")
            }
            WalkSessionManager.shared.afterDataChanged(context: context)
        }
    }
}
