import DogWalkCore
import Foundation
import Observation

@MainActor
@Observable
final class AppSettingsStore {
    static let shared = AppSettingsStore()

    static let publicSiteURL = URL(string: "https://yuyun2000.github.io/dogwalk/")!
    static let publicPrivacyPolicyURL = URL(string: "https://yuyun2000.github.io/dogwalk/privacy.html")!
    static let publicSupportURL = URL(string: "https://yuyun2000.github.io/dogwalk/support.html")!
    static let supportEmail = "martinyun@gmail.com"

    private let defaults: UserDefaults

    /// 是否启用 iCloud（CloudKit 私有数据库）跨设备自动同步（默认开启，绑定系统 Apple 账号，无需单独登录）。
    var iCloudSyncEnabled: Bool {
        didSet { defaults.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled) }
    }

    /// 是否在默认首页展开全部模块与问候语（自动随 demo 环境隔离，不再通过标准 UserDefaults 串态）。
    var showFullHome: Bool {
        didSet { defaults.set(showFullHome, forKey: Keys.showFullHome) }
    }

    var selectedDogIDString: String {
        didSet { defaults.set(selectedDogIDString, forKey: Keys.selectedDogID) }
    }

    var homeLatitude: Double? {
        didSet { persistOptionalDouble(homeLatitude, forKey: Keys.homeLat) }
    }

    var homeLongitude: Double? {
        didSet { persistOptionalDouble(homeLongitude, forKey: Keys.homeLon) }
    }

    var homeLabel: String {
        didSet { defaults.set(homeLabel, forKey: Keys.homeLabel) }
    }

    var tripDistanceThresholdKm: Double {
        didSet { defaults.set(tripDistanceThresholdKm, forKey: Keys.tripThresholdKm) }
    }

    var hkWriteMode: HealthKitWorkoutWriteMode {
        didSet { defaults.set(hkWriteMode.rawValue, forKey: Keys.hkWriteMode) }
    }

    var weatherTipEnabled: Bool {
        didSet { defaults.set(weatherTipEnabled, forKey: Keys.weatherTipEnabled) }
    }

    var autoEndGuardEnabled: Bool {
        didSet { defaults.set(autoEndGuardEnabled, forKey: Keys.autoEndGuardEnabled) }
    }

    var uiLayout: AgentUILayoutSpec {
        didSet { persistUILayout() }
    }

    /// 每次应用 Agent 界面设计前自动留存上一版快照，支持一键撤销回滚。
    var previousUILayout: AgentUILayoutSpec? {
        didSet { persistPreviousUILayout() }
    }

    /// Agent 界面定制权限等级（只读 / 草案审批 / 最高权限自动托管）。
    var agentUIAuthority: AgentUIAuthorityMode {
        didSet { defaults.set(agentUIAuthority.rawValue, forKey: Keys.agentUIAuthority) }
    }

    // 提醒配置
    var unwalkedReminderEnabled: Bool {
        didSet { defaults.set(unwalkedReminderEnabled, forKey: Keys.unwalkedEnabled) }
    }
    var unwalkedReminderHour: Int {
        didSet { defaults.set(unwalkedReminderHour, forKey: Keys.unwalkedHour) }
    }
    var unwalkedReminderMinute: Int {
        didSet { defaults.set(unwalkedReminderMinute, forKey: Keys.unwalkedMinute) }
    }
    var poopOverdueReminderEnabled: Bool {
        didSet { defaults.set(poopOverdueReminderEnabled, forKey: Keys.poopEnabled) }
    }
    var poopOverdueHours: Int {
        didSet { defaults.set(poopOverdueHours, forKey: Keys.poopHours) }
    }
    var puppyCapAlertEnabled: Bool {
        didSet { defaults.set(puppyCapAlertEnabled, forKey: Keys.puppyCapAlert) }
    }

    // Agent 开放读取配置
    var agentSyncEnabled: Bool {
        didSet { defaults.set(agentSyncEnabled, forKey: Keys.agentSyncEnabled) }
    }
    var agentFolderBookmark: Data? {
        didSet { defaults.set(agentFolderBookmark, forKey: Keys.agentBookmark) }
    }
    var agentFolderName: String {
        didSet { defaults.set(agentFolderName, forKey: Keys.agentFolderName) }
    }
    var agentLastSyncDate: Date? {
        didSet { defaults.set(agentLastSyncDate, forKey: Keys.agentLastSync) }
    }
    var agentPrivacy: AgentPrivacySettings {
        didSet { persistPrivacySettings() }
    }

    private enum Keys {
        static let iCloudSyncEnabled = "settings.iCloudSyncEnabled"
        static let showFullHome = "walks.showFullHome"
        static let selectedDogID = "settings.selectedDogID"
        static let homeLat = "settings.homeLat"
        static let homeLon = "settings.homeLon"
        static let homeLabel = "settings.homeLabel"
        static let tripThresholdKm = "settings.tripThresholdKm"
        static let hkWriteMode = "settings.hkWriteMode"
        static let weatherTipEnabled = "settings.weatherTipEnabled"
        static let autoEndGuardEnabled = "settings.autoEndGuardEnabled"
        static let uiLayout = "settings.uiLayout.v1"
        static let previousUILayout = "settings.previousUILayout.v1"
        static let agentUIAuthority = "settings.agentUIAuthority"
        static let unwalkedEnabled = "settings.unwalkedEnabled"
        static let unwalkedHour = "settings.unwalkedHour"
        static let unwalkedMinute = "settings.unwalkedMinute"
        static let poopEnabled = "settings.poopEnabled"
        static let poopHours = "settings.poopHours"
        static let puppyCapAlert = "settings.puppyCapAlert"
        static let agentSyncEnabled = "settings.agentSyncEnabled"
        static let agentBookmark = "settings.agentBookmark"
        static let agentFolderName = "settings.agentFolderName"
        static let agentLastSync = "settings.agentLastSync"
        static let agentPrivacy = "settings.agentPrivacy"
    }

    init(defaults: UserDefaults? = nil) {
        let store: UserDefaults
        if let defaults {
            store = defaults
        } else if DogWalkModelContainer.isStoreDemoMode {
            let demoSuite = "com.yunxuanwu.dogwalk.storeDemo"
            UserDefaults.standard.removePersistentDomain(forName: demoSuite)
            store = UserDefaults(suiteName: demoSuite) ?? .standard
        } else {
            store = UserDefaults(suiteName: DogWalkSchema.appGroupID) ?? .standard
        }
        self.defaults = store

        self.iCloudSyncEnabled = store.object(forKey: Keys.iCloudSyncEnabled) as? Bool ?? true
        self.showFullHome = store.bool(forKey: Keys.showFullHome)

        self.selectedDogIDString = store.string(forKey: Keys.selectedDogID) ?? ""
        self.homeLatitude = store.object(forKey: Keys.homeLat) as? Double
        self.homeLongitude = store.object(forKey: Keys.homeLon) as? Double
        self.homeLabel = store.string(forKey: Keys.homeLabel) ?? ""
        let savedThreshold = store.double(forKey: Keys.tripThresholdKm)
        self.tripDistanceThresholdKm = savedThreshold > 0 ? savedThreshold : 30.0
        self.hkWriteMode = store.string(forKey: Keys.hkWriteMode).flatMap(HealthKitWorkoutWriteMode.init(rawValue:)) ?? .otherProtectVO2
        self.weatherTipEnabled = store.object(forKey: Keys.weatherTipEnabled) as? Bool ?? true
        self.autoEndGuardEnabled = store.object(forKey: Keys.autoEndGuardEnabled) as? Bool ?? true
        if let layoutData = store.data(forKey: Keys.uiLayout),
           let decoded = try? DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: layoutData) {
            self.uiLayout = decoded.sanitized()
        } else {
            self.uiLayout = .default
        }
        if let prevData = store.data(forKey: Keys.previousUILayout),
           let decodedPrev = try? DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: prevData) {
            self.previousUILayout = decodedPrev.sanitized()
        } else {
            self.previousUILayout = nil
        }
        self.agentUIAuthority = store.string(forKey: Keys.agentUIAuthority).flatMap(AgentUIAuthorityMode.init(rawValue:)) ?? .approvalRequired

        self.unwalkedReminderEnabled = store.bool(forKey: Keys.unwalkedEnabled)
        self.unwalkedReminderHour = store.object(forKey: Keys.unwalkedHour) as? Int ?? 20
        self.unwalkedReminderMinute = store.object(forKey: Keys.unwalkedMinute) as? Int ?? 0
        self.poopOverdueReminderEnabled = store.bool(forKey: Keys.poopEnabled)
        self.poopOverdueHours = store.object(forKey: Keys.poopHours) as? Int ?? 14
        self.puppyCapAlertEnabled = store.object(forKey: Keys.puppyCapAlert) as? Bool ?? true

        self.agentSyncEnabled = store.bool(forKey: Keys.agentSyncEnabled)
        self.agentFolderBookmark = store.data(forKey: Keys.agentBookmark)
        self.agentFolderName = store.string(forKey: Keys.agentFolderName) ?? ""
        self.agentLastSyncDate = store.object(forKey: Keys.agentLastSync) as? Date

        if let data = store.data(forKey: Keys.agentPrivacy),
           let decoded = try? DogWalkJSON.makeDecoder().decode(AgentPrivacySettings.self, from: data) {
            self.agentPrivacy = decoded
        } else {
            self.agentPrivacy = AgentPrivacySettings()
        }
    }

    var selectedDogID: UUID? {
        get { UUID(uuidString: selectedDogIDString) }
        set { selectedDogIDString = newValue?.uuidString ?? "" }
    }

    var homeCoordinate: GeoCoordinate? {
        guard let lat = homeLatitude, let lon = homeLongitude else { return nil }
        let coord = GeoCoordinate(latitude: lat, longitude: lon)
        return coord.isValid ? coord : nil
    }

    var effectiveAgentPrivacy: AgentPrivacySettings {
        var copy = agentPrivacy
        copy.homeCenter = homeCoordinate
        return copy
    }

    func setHome(coordinate: GeoCoordinate, label: String) {
        homeLatitude = coordinate.latitude
        homeLongitude = coordinate.longitude
        homeLabel = label
        var p = agentPrivacy
        p.homeCenter = coordinate
        agentPrivacy = p
    }

    func clearHome() {
        homeLatitude = nil
        homeLongitude = nil
        homeLabel = ""
        var p = agentPrivacy
        p.homeCenter = nil
        agentPrivacy = p
    }

    /// 应用 Agent 设计的界面方案并自动保留上一版快照用于一键撤销。
    func applyAgentLayout(_ proposed: AgentUILayoutSpec, designer: String? = nil) {
        previousUILayout = uiLayout
        var clean = proposed.sanitized()
        if let designer, !designer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clean.designedBy = String(designer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        }
        clean.updatedAt = .now
        uiLayout = clean
    }

    /// 撤销最近一次 Agent 或主题修改，还原到上一版快照。
    @discardableResult
    func revertToPreviousUILayout() -> Bool {
        guard let prev = previousUILayout else { return false }
        uiLayout = prev.sanitized()
        previousUILayout = nil
        return true
    }

    func exportBackupSettings() -> AppBackupSettingsDTO {
        AppBackupSettingsDTO(
            selectedDogID: selectedDogID,
            homeLatitude: homeLatitude,
            homeLongitude: homeLongitude,
            homeLabel: homeLabel,
            tripDistanceThresholdKm: tripDistanceThresholdKm,
            hkWriteMode: hkWriteMode,
            weatherTipEnabled: weatherTipEnabled,
            autoEndGuardEnabled: autoEndGuardEnabled,
            unwalkedReminderEnabled: unwalkedReminderEnabled,
            unwalkedReminderHour: unwalkedReminderHour,
            unwalkedReminderMinute: unwalkedReminderMinute,
            poopOverdueReminderEnabled: poopOverdueReminderEnabled,
            poopOverdueHours: poopOverdueHours,
            puppyCapAlertEnabled: puppyCapAlertEnabled,
            uiLayout: uiLayout.sanitized(),
            agentPrivacy: effectiveAgentPrivacy
        )
    }

    func applyBackupSettings(_ dto: AppBackupSettingsDTO) {
        selectedDogID = dto.selectedDogID
        homeLatitude = dto.homeLatitude
        homeLongitude = dto.homeLongitude
        homeLabel = dto.homeLabel
        tripDistanceThresholdKm = dto.tripDistanceThresholdKm
        hkWriteMode = dto.hkWriteMode
        weatherTipEnabled = dto.weatherTipEnabled
        autoEndGuardEnabled = dto.autoEndGuardEnabled
        unwalkedReminderEnabled = dto.unwalkedReminderEnabled
        unwalkedReminderHour = dto.unwalkedReminderHour
        unwalkedReminderMinute = dto.unwalkedReminderMinute
        poopOverdueReminderEnabled = dto.poopOverdueReminderEnabled
        poopOverdueHours = dto.poopOverdueHours
        puppyCapAlertEnabled = dto.puppyCapAlertEnabled
        uiLayout = dto.uiLayout.sanitized()
        var p = dto.agentPrivacy
        p.homeCenter = homeCoordinate
        agentPrivacy = p
    }

    static let themeGuideURL = publicSiteURL.appendingPathComponent("theme.html")
    static let themeExample = ##"{"name":"海盐薄荷","accent":"#14735F","background":"#EFF8F5","card":"#FFFFFF","text":"#163C32"}"##

    /// 不携带当前布局、用户自定义文案或记录。离线模型也能直接照例返回配色。
    var agentDesignPromptGuide: String {
        """
        为「带狗去」设计主题。只输出一个 JSON 对象，不要解释。指南 \(Self.themeGuideURL.absoluteString)
        无法读网页也可直接按此例换色，保证文字清晰，颜色用 #RRGGBB。
        \(Self.themeExample)
        我的风格偏好：
        """
    }

    private func persistOptionalDouble(_ value: Double?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func persistPrivacySettings() {
        if let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(agentPrivacy) {
            defaults.set(data, forKey: Keys.agentPrivacy)
        }
    }

    private func persistUILayout() {
        if let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(uiLayout.sanitized()) {
            defaults.set(data, forKey: Keys.uiLayout)
        }
    }

    private func persistPreviousUILayout() {
        if let prev = previousUILayout,
           let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(prev.sanitized()) {
            defaults.set(data, forKey: Keys.previousUILayout)
        } else {
            defaults.removeObject(forKey: Keys.previousUILayout)
        }
    }

    func resetUILayoutToDefault() {
        previousUILayout = uiLayout
        uiLayout = .default
    }
}
