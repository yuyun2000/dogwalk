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
    static let icpFilingNumber = "粤ICP备2026215529号-1A"
    static let icpFilingURL = URL(string: "https://beian.miit.gov.cn/")!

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

    var sportRecording: Bool {
        didSet { defaults.set(sportRecording, forKey: Keys.sportRecording) }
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

    // StickS3 硬件项圈 BLE 配对与自动同步配置
    var pairedCollarPeripheralID: String? {
        didSet { persistOptionalString(pairedCollarPeripheralID, forKey: Keys.pairedCollarPeripheralID) }
    }
    var pairedCollarName: String {
        didSet { defaults.set(pairedCollarName, forKey: Keys.pairedCollarName) }
    }
    var pairedCollarDogID: UUID? {
        didSet { persistOptionalString(pairedCollarDogID?.uuidString, forKey: Keys.pairedCollarDogID) }
    }
    var collarAutoSyncEnabled: Bool {
        didSet { defaults.set(collarAutoSyncEnabled, forKey: Keys.collarAutoSyncEnabled) }
    }
    var collarAutoStartWalkEnabled: Bool {
        didSet { defaults.set(collarAutoStartWalkEnabled, forKey: Keys.collarAutoStartWalkEnabled) }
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
        static let sportRecording = "settings.sportRecording"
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
        static let pairedCollarPeripheralID = "settings.collar.peripheralID"
        static let pairedCollarName = "settings.collar.name"
        static let pairedCollarDogID = "settings.collar.dogID"
        static let collarAutoSyncEnabled = "settings.collar.autoSyncEnabled"
        static let collarAutoStartWalkEnabled = "settings.collar.autoStartWalkEnabled"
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
        self.sportRecording = store.bool(forKey: Keys.sportRecording)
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

        self.pairedCollarPeripheralID = store.string(forKey: Keys.pairedCollarPeripheralID)
        self.pairedCollarName = store.string(forKey: Keys.pairedCollarName) ?? ""
        self.pairedCollarDogID = store.string(forKey: Keys.pairedCollarDogID).flatMap(UUID.init(uuidString:))
        self.collarAutoSyncEnabled = store.object(forKey: Keys.collarAutoSyncEnabled) as? Bool ?? true
        self.collarAutoStartWalkEnabled = store.object(forKey: Keys.collarAutoStartWalkEnabled) as? Bool ?? true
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

    /// Repair pre-existing in-memory layouts when an editor opens, just as on import and reload.
    func restoreEssentialLayoutEntries() {
        let tabs = uiLayout.effectiveNavigationTabs.filter(\.enabled).map(\.kind)
        if !tabs.contains(.walks) || !tabs.contains(.settings) ||
            !uiLayout.phoneHomeModules.contains(where: { $0.kind == .quickActions && $0.enabled }) {
            uiLayout = uiLayout.sanitized()
        }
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
    static let layoutExample = ##"{"name":"松林漫步","accent":"#25644F","background":"#F0F6F0","card":"#FFFFFF","text":"#183C30","modules":[{"kind":"quickActions","shape":"capsule"},{"kind":"todayProgressHero","shape":"chamfered","style":"compact","hide":["avatar"]},{"kind":"weeklyOverviewMini","span":1,"shape":"rounded"},{"kind":"footprintsMini","span":1,"shape":"square"}],"actions":[{"action":"startWalk","prominent":true,"shape":"capsule"},"logWater","openStats"],"tabs":["walks","footprints","settings"]}"##

    /// Both prompts use public examples. Current cards, greetings, records and device state stay local.
    var agentDesignPromptGuide: String {
        """
        请先读 \(Self.themeGuideURL.absoluteString) ，为「带狗去」设计主题与布局。即使只有一个风格词，也请主动安排首页模块的去留、顺序、单双列、形状和快捷动作。仅换色时省略布局。只返回一个 JSON 对象。无法访问指南时可参考 {"modules":["quickActions","todayProgressHero"],"actions":["startWalk","logWater"]}。
        我的需求：
        """
    }

    var offlineDesignPromptGuide: String {
        """
        你是「带狗去」的 iPhone 与 Apple Watch 界面设计师。即使我只给一个风格词，也请主动设计配色、模块取舍、顺序、行列、形状和操作。全部规则已在下方，无需联网。仅返回一个合法 JSON 对象，键和字符串用英文双引号。字段按需填写，未写字段沿用当前设置。数组整组替换，请列全要保留的项目。仅换色时省略布局字段。可用 reason 简述变化。不要生成代码、链接或虚构健康数据。

        首页
        modules 按从上到下的顺序只列想展示的模块。每项可写模块名或对象，kind 为模块名。可选 title 为短标题，span 为 2 全宽或 1 半宽，相邻两个半宽并排，窄屏可转单列。shape 用 rounded 圆角、square 直角、capsule 胶囊（高卡用大圆角）或 chamfered 切角。今日进度和快捷操作可设 style 为 compact、standard、hero、minimal。
        可选模块有 greetingHeader 问候、weatherPawTip 天气、agentBriefing 贴士、todayProgressHero 今日进度、quickActions 快捷操作（必留）、standalonePotty 居家记录、weeklyOverviewMini 周趋势、dogProfileMini 狗狗档案、footprintsMini 足迹、recentWalks 时间线（limit 为 1 至 100 的整数）。天气和记录按实际条件显示。
        hide 是要隐藏的子元素名数组。进度可藏 ringGauge、avatar、ageBadge、walkCount、watchBadge、pottyPills，问候可藏 headline、subtitle，天气可藏 detail，默认快捷操作可藏 pee、poop，时间线可藏 walkerName、photoIcon、sourceBadge、pottyCounts。顶层 customGreeting 为问候语，agentBriefing 为含 title、message 和可选 badge 的对象。

        操作与导航
        actions 为最多 6 个快捷按钮，每项写动作名或含 action 的对象，可加 title、icon、tintHex、shape、prominent。prominent 为 true 的主按钮先独占一行。toolbar 为最多 4 个工具栏动作名，phoneChrome.homeTitle 可改首页标题。图标用 SF Symbols。
        动作仅限 startWalk（必须保留）、logPee、logPoop、logWater、openStats、openManualWalk、openFootprints、openDogs、openSettings、openThemeSettings。默认从设置进入主题页。
        tabs 按顺序列出可见页 walks、footprints、dogs、settings，保留 walks 和 settings。可用含 kind、customTitle、customSymbol 的对象。隐藏的足迹和狗狗可从首页「更多」访问。defaultTab 选可见页。

        自定义卡片
        cards 最多 8 张，每张填唯一 id、title、template（note、metrics、checklist、progress、actionLauncher），用 {"card":"对应的id"} 放到 modules 中。可选 subtitle、badge、icon、accentHex、backgroundHex、progressValue（0 至 1）、items。items 最多 8 项，每项填 label，可选 value、icon、done、action、tintHex。

        视觉
        name 为主题名，accent 主色、background 背景、card 卡片、text 文字。颜色均用 #RRGGBB，保证文字清晰。可选 appearance（system、light、dark）、surfaceStyle（warmPaper、liquidGlass、softElevated、outlinedMinimal、tintedGradient）、typography（rounded、editorialSerif、modernSans、technicalMono）、density（compact、comfortable、spacious）、cardCornerRadius（8 至 32）、shadowIntensity（0 至 1.5）。
        也可用 themeTokens 内的 customThemeName、上述风格字段、lightPalette 和 darkPalette。色板可含 canvasHex、canvasGradientEndHex、cardHex、innerChipHex、cardBorderHex、accentHex、secondaryAccentHex、primaryTextHex、secondaryTextHex、onAccentHex。不要重复指定同一颜色。

        手表
        watchLayout 对象可设 accentHex、深色 backgroundHex、pageOrder（controls、quickLog、status 三页各一次）、defaultActivePage（从 0 开始）、quickButtons（pee、poop、social、water）、buttonLabels（按按钮名设置短文案）、primaryMetrics（duration、distance、puppyCap、heartRate）、compactMetrics（布尔值 true 或 false）、idleHeadline、idleTipText、showIdleTip（布尔值）、quickSocialTitles（字符串数组）。

        布局示例
        \(Self.layoutExample)
        我的需求：
        """
    }

    func clearPairedCollar() {
        pairedCollarPeripheralID = nil
        pairedCollarName = ""
    }

    private func persistOptionalDouble(_ value: Double?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func persistOptionalString(_ value: String?, forKey key: String) {
        if let value, !value.isEmpty {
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
