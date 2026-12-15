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

    /// 一键复制给任意 AI / Agent（ChatGPT / Claude / DeepSeek / 豆包 / 本地 Agent）的自包含设计提示词。
    /// 无需配置 MCP 服务器，用户复制 AI 回复粘贴回 App 即可自动解析预览并生效。
    var agentDesignPromptGuide: String {
        let currentJSON: String = {
            if let data = try? DogWalkJSON.makeEncoder(prettyPrinted: false).encode(uiLayout.sanitized()),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return "{}"
        }()
        return """
        请帮我为 iOS + Apple Watch 应用「带狗去（DogWalk）」设计一套全新的界面主题与布局方案（Agent UI DSL v2.0）。
        你可以直接通过输出一段纯 JSON 来全面接管整个 App 的样式、元素显隐与摆放位置（我会直接复制你的回复粘贴回 App 自动解析生效，无需任何服务器）。

        【你拥有的最高设计权限（全部字段均为可选，未写字段保留原配置）】
        1. `themeTokens`（完整视觉设计系统）：
           - `customThemeName`：自定义主题名（如「京都抹茶」「海盐薄荷」「暗夜机能」）
           - `appearance`：`"system"` | `"light"` | `"dark"`
           - `surfaceStyle`：`"warmPaper"`（暖纸手账）| `"liquidGlass"`（液态玻璃）| `"softElevated"`（柔和浮雕）| `"outlinedMinimal"`（极简描边）| `"tintedGradient"`（微光渐变）
           - `typography`：`"rounded"`（圆润）| `"editorialSerif"`（衬线手账）| `"modernSans"`（现代默认）| `"technicalMono"`（仪表等宽）
           - `density`：`"compact"` | `"comfortable"` | `"spacious"`
           - `cardCornerRadius`：8 到 32 的数字；`shadowIntensity`：0 到 1.5
           - `lightPalette` / `darkPalette`：10 色板（均为 `#RRGGBB`）：`canvasHex`, `canvasGradientEndHex`, `cardHex`, `innerChipHex`, `cardBorderHex`, `accentHex`, `secondaryAccentHex`, `primaryTextHex`, `secondaryTextHex`, `onAccentHex`
        2. `navigationTabs` & `defaultTab`（底部 Tab 栏）：
           - 数组每项 `{ "kind": "walks"|"footprints"|"dogs"|"settings", "enabled": true/false, "customTitle": "自定义名", "customSymbol": "SF Symbol" }`（`settings` 始终保留防锁死）
        3. `phoneChrome`（首页顶部与快捷区）：
           - `homeTitle`（自定义导航标题）、`toolbarActions`（最多 4 个：`startWalk`/`logPee`/`logPoop`/`logWater`/`openStats`/`openThemeSettings`/`openManualWalk`/`openFootprints`/`openDogs`/`openSettings`）
           - `quickActionButtons`（自定义快捷按钮数组：`{ "action", "title", "icon", "tintHex", "prominent": true/false }`）
        4. `customCards`（最多 8 张原创首页卡片）：
           - 每项 `{ "id": "唯一id", "template": "note"|"metrics"|"checklist"|"progress"|"actionLauncher", "title", "subtitle", "badge", "icon", "accentHex", "backgroundHex", "progressValue": 0..1, "items": [{ "label", "value", "icon", "done", "action", "tintHex" }] }`
        5. `phoneHomeModules`（首页模块顺序、双列并排与子元素隐藏）：
           - 内置 `kind`：`greetingHeader`, `weatherPawTip`, `agentBriefing`, `todayProgressHero`, `quickActions`, `standalonePotty`, `weeklyOverviewMini`, `dogProfileMini`, `footprintsMini`, `recentWalks`, `customCard`
           - 每项支持：`enabled`, `customTitle`, `columnSpan`（`1`=半宽，相邻两个自动双列并排；`2`=全宽）, `maxItems`, `customCardID`, `hiddenElements`（如 `todayProgressHero` 可藏 `ringGauge`/`avatar`/`ageBadge`/`walkCount`/`watchBadge`/`pottyPills`；`greetingHeader` 可藏 `themeBadge`/`subtitle`；`recentWalks` 可藏 `walkerName`/`photoIcon`/`sourceBadge`/`pottyCounts`）
        6. `customGreeting`（首页问候语）& `agentBriefing`（`{ "title", "message", "badge" }`）
        7. `watchLayout`（Apple Watch 全权编排）：
           - `accentHex`, `backgroundHex`, `pageOrder`（`controls`/`quickLog`/`status` 顺序）, `defaultActivePage`, `quickButtons`（`pee`/`poop`/`social`/`water`）, `buttonLabels`（自定义短文案）, `primaryMetrics`（`duration`/`distance`/`puppyCap`/`heartRate`）, `idleHeadline`, `idleTipText`, `compactMetrics`

        【我当前生效的 ui_layout.json】
        ```json
        \(currentJSON)
        ```

        【输出要求】
        - 请先简短说明你的设计思路，然后**务必给出一个完整可解析的 ```json ... ``` 代码块**（只需包含你修改或新增的字段即可，顶层可写 `"designedBy": "你的名字"`）。
        - 接下来我会告诉你我想要的风格和首页摆放想法：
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
