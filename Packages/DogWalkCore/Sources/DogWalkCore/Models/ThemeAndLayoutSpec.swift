import Foundation

// MARK: - 1. 内置温馨主题系统与全权限设计 Token（Agent UI DSL v2）

public enum AppThemePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case sunlitMeadow
    case oatLatte
    case ultraNight
    case sunsetCoast

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = AppThemePreset(rawValue: raw) ?? .sunlitMeadow
    }

    public var displayName: String {
        switch self {
        case .sunlitMeadow: "暖阳草坪"
        case .oatLatte: "燕麦奶咖"
        case .ultraNight: "星夜 Ultra"
        case .sunsetCoast: "落日海岸"
        }
    }

    public var subtitle: String {
        switch self {
        case .sunlitMeadow: "奶油纸感底色 + 暖松绿与杏橙，温柔清新"
        case .oatLatte: "燕麦奶咖与柔粉点缀的温润手账治愈系"
        case .ultraNight: "深碳钛与国际橙，契合 Apple Watch Ultra"
        case .sunsetCoast: "傍晚余晖珊瑚橙与暮色暖调，适合日落散步"
        }
    }

    public var defaultAccentHex: String {
        switch self {
        case .sunlitMeadow: "#27855B"
        case .oatLatte: "#7D5B42"
        case .ultraNight: "#FF6B2B"
        case .sunsetCoast: "#C9412F"
        }
    }

    public var secondaryAccentHex: String {
        switch self {
        case .sunlitMeadow: "#E87A48"
        case .oatLatte: "#DF7C91"
        case .ultraNight: "#34C77B"
        case .sunsetCoast: "#F5A642"
        }
    }
}

public enum CardCornerStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact
    case cozy
    case plush

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = CardCornerStyle(rawValue: raw) ?? .cozy
    }

    public var displayName: String {
        switch self {
        case .compact: "利落（14pt）"
        case .cozy: "温馨圆润（20pt）"
        case .plush: "柔和手账（26pt）"
        }
    }

    public var radius: Double {
        switch self {
        case .compact: 14
        case .cozy: 20
        case .plush: 26
        }
    }
}

/// 外观明暗模式（允许 Agent 为特定主题指定浅色、深色或跟随系统）。
public enum AgentAppearanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentAppearanceMode(rawValue: try c.decode(String.self)) ?? .system
    }

    public var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色画布"
        case .dark: "深色画布"
        }
    }
}

/// 卡片表面材质风格（Agent 可自由切换纸感、玻璃感、浮雕感、极简描边或柔彩渐变）。
public enum AgentSurfaceStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case warmPaper
    case liquidGlass
    case softElevated
    case outlinedMinimal
    case tintedGradient

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentSurfaceStyle(rawValue: try c.decode(String.self)) ?? .warmPaper
    }

    public var displayName: String {
        switch self {
        case .warmPaper: "暖纸手账"
        case .liquidGlass: "液态玻璃"
        case .softElevated: "柔和浮雕"
        case .outlinedMinimal: "极简描边"
        case .tintedGradient: "微光渐变"
        }
    }
}

/// 字体气质风格。
public enum AgentTypographyStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case rounded
    case editorialSerif
    case modernSans
    case technicalMono

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentTypographyStyle(rawValue: try c.decode(String.self)) ?? .modernSans
    }

    public var displayName: String {
        switch self {
        case .rounded: "圆润亲和"
        case .editorialSerif: "衬线手账"
        case .modernSans: "现代默认"
        case .technicalMono: "仪表等宽"
        }
    }
}

/// 首页信息与间距密度。
public enum AgentLayoutDensity: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact
    case comfortable
    case spacious

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentLayoutDensity(rawValue: try c.decode(String.self)) ?? .comfortable
    }

    public var displayName: String {
        switch self {
        case .compact: "紧凑高密"
        case .comfortable: "舒适均衡"
        case .spacious: "舒展留白"
        }
    }

    public var sectionSpacing: Double {
        switch self {
        case .compact: 10
        case .comfortable: 16
        case .spacious: 20
        }
    }

    public var cardPadding: Double {
        switch self {
        case .compact: 12
        case .comfortable: 16
        case .spacious: 18
        }
    }
}

/// 完整色彩系统覆盖：Agent 可覆盖任意单一或全部界面颜色，彻底突破内置预设限制。
public struct AgentColorPaletteOverride: Codable, Hashable, Sendable {
    public var canvasHex: String?
    public var canvasGradientEndHex: String?
    public var cardHex: String?
    public var innerChipHex: String?
    public var cardBorderHex: String?
    public var accentHex: String?
    public var secondaryAccentHex: String?
    public var primaryTextHex: String?
    public var secondaryTextHex: String?
    public var onAccentHex: String?

    public init(
        canvasHex: String? = nil,
        canvasGradientEndHex: String? = nil,
        cardHex: String? = nil,
        innerChipHex: String? = nil,
        cardBorderHex: String? = nil,
        accentHex: String? = nil,
        secondaryAccentHex: String? = nil,
        primaryTextHex: String? = nil,
        secondaryTextHex: String? = nil,
        onAccentHex: String? = nil
    ) {
        self.canvasHex = canvasHex
        self.canvasGradientEndHex = canvasGradientEndHex
        self.cardHex = cardHex
        self.innerChipHex = innerChipHex
        self.cardBorderHex = cardBorderHex
        self.accentHex = accentHex
        self.secondaryAccentHex = secondaryAccentHex
        self.primaryTextHex = primaryTextHex
        self.secondaryTextHex = secondaryTextHex
        self.onAccentHex = onAccentHex
    }

    public var isEmpty: Bool {
        canvasHex == nil && canvasGradientEndHex == nil && cardHex == nil &&
        innerChipHex == nil && cardBorderHex == nil && accentHex == nil &&
        secondaryAccentHex == nil && primaryTextHex == nil && secondaryTextHex == nil &&
        onAccentHex == nil
    }

    public func sanitized() -> AgentColorPaletteOverride? {
        let out = AgentColorPaletteOverride(
            canvasHex: AgentThemeTokens.normalizeHex(canvasHex),
            canvasGradientEndHex: AgentThemeTokens.normalizeHex(canvasGradientEndHex),
            cardHex: AgentThemeTokens.normalizeHex(cardHex),
            innerChipHex: AgentThemeTokens.normalizeHex(innerChipHex),
            cardBorderHex: AgentThemeTokens.normalizeHex(cardBorderHex),
            accentHex: AgentThemeTokens.normalizeHex(accentHex),
            secondaryAccentHex: AgentThemeTokens.normalizeHex(secondaryAccentHex),
            primaryTextHex: AgentThemeTokens.normalizeHex(primaryTextHex),
            secondaryTextHex: AgentThemeTokens.normalizeHex(secondaryTextHex),
            onAccentHex: AgentThemeTokens.normalizeHex(onAccentHex)
        )
        return out.isEmpty ? nil : out
    }
}

/// 全权限视觉 Design Tokens：支持 Agent 独立设计全新主题名称、色彩体系、材质、字体、密度、圆角与阴影。
public struct AgentThemeTokens: Codable, Hashable, Sendable {
    public var customThemeName: String?
    public var appearance: AgentAppearanceMode?
    public var surfaceStyle: AgentSurfaceStyle?
    public var typography: AgentTypographyStyle?
    public var density: AgentLayoutDensity?
    public var cardCornerRadius: Double?
    public var shadowIntensity: Double?
    public var lightPalette: AgentColorPaletteOverride?
    public var darkPalette: AgentColorPaletteOverride?

    public init(
        customThemeName: String? = nil,
        appearance: AgentAppearanceMode? = nil,
        surfaceStyle: AgentSurfaceStyle? = nil,
        typography: AgentTypographyStyle? = nil,
        density: AgentLayoutDensity? = nil,
        cardCornerRadius: Double? = nil,
        shadowIntensity: Double? = nil,
        lightPalette: AgentColorPaletteOverride? = nil,
        darkPalette: AgentColorPaletteOverride? = nil
    ) {
        self.customThemeName = customThemeName
        self.appearance = appearance
        self.surfaceStyle = surfaceStyle
        self.typography = typography
        self.density = density
        self.cardCornerRadius = cardCornerRadius
        self.shadowIntensity = shadowIntensity
        self.lightPalette = lightPalette
        self.darkPalette = darkPalette
    }

    public static func normalizeHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, UInt64(cleaned, radix: 16) != nil else { return nil }
        return "#\(cleaned.uppercased())"
    }

    public func sanitized() -> AgentThemeTokens {
        var copy = self
        if let name = copy.customThemeName {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.customThemeName = trimmed.isEmpty ? nil : String(trimmed.prefix(24))
        }
        if let r = copy.cardCornerRadius {
            copy.cardCornerRadius = r.isFinite ? min(max(r, 8), 32) : nil
        }
        if let s = copy.shadowIntensity {
            copy.shadowIntensity = s.isFinite ? min(max(s, 0), 1.5) : nil
        }
        copy.lightPalette = copy.lightPalette?.sanitized()
        copy.darkPalette = copy.darkPalette?.sanitized()
        return copy
    }
}

// MARK: - 2. 导航 Tab 栏、工具栏与快捷动作编排

public enum AppTabKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case walks
    case footprints
    case dogs
    case settings

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AppTabKind(rawValue: try c.decode(String.self)) ?? .walks
    }

    public var defaultTitle: String {
        switch self {
        case .walks: "遛狗"
        case .footprints: "足迹"
        case .dogs: "狗狗"
        case .settings: "设置"
        }
    }

    public var defaultSymbol: String {
        switch self {
        case .walks: "figure.walk"
        case .footprints: "map"
        case .dogs: "pawprint.fill"
        case .settings: "gearshape"
        }
    }
}

public struct AgentTabConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: String { kind.rawValue }
    public var kind: AppTabKind
    public var enabled: Bool
    public var customTitle: String?
    public var customSymbol: String?

    public init(
        kind: AppTabKind,
        enabled: Bool = true,
        customTitle: String? = nil,
        customSymbol: String? = nil
    ) {
        self.kind = kind
        self.enabled = enabled
        self.customTitle = customTitle
        self.customSymbol = customSymbol
    }
}

/// Agent 可绑定到首页快捷按钮、工具栏或自定义动作卡的安全原生动作。
public enum AgentAppActionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case startWalk
    case logPee
    case logPoop
    case logWater
    case openStats
    case openThemeSettings
    case openManualWalk
    case openFootprints
    case openDogs
    case openSettings

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentAppActionKind(rawValue: try c.decode(String.self)) ?? .startWalk
    }

    public var defaultTitle: String {
        switch self {
        case .startWalk: "开始遛狗"
        case .logPee: "随手记尿尿"
        case .logPoop: "随手记便便"
        case .logWater: "记一次喝水"
        case .openStats: "统计"
        case .openThemeSettings: "主题"
        case .openManualWalk: "补录"
        case .openFootprints: "足迹地图"
        case .openDogs: "狗狗档案"
        case .openSettings: "设置"
        }
    }

    public var defaultSymbol: String {
        switch self {
        case .startWalk: "figure.walk"
        case .logPee: "drop.fill"
        case .logPoop: "leaf.fill"
        case .logWater: "cup.and.saucer.fill"
        case .openStats: "chart.bar.xaxis"
        case .openThemeSettings: "paintpalette"
        case .openManualWalk: "plus.circle"
        case .openFootprints: "map.fill"
        case .openDogs: "pawprint.fill"
        case .openSettings: "gearshape.fill"
        }
    }
}

public struct AgentQuickActionButtonSpec: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var action: AgentAppActionKind
    public var title: String?
    public var icon: String?
    public var tintHex: String?
    public var prominent: Bool
    public var shape: PhoneHomeModuleShape?

    public init(
        id: String = UUID().uuidString,
        action: AgentAppActionKind,
        title: String? = nil,
        icon: String? = nil,
        tintHex: String? = nil,
        prominent: Bool = false,
        shape: PhoneHomeModuleShape? = nil
    ) {
        self.id = id
        self.action = action
        self.title = title
        self.icon = icon
        self.tintHex = tintHex
        self.prominent = prominent
        self.shape = shape
    }

    enum CodingKeys: String, CodingKey {
        case id, action, title, icon, tintHex, prominent, shape
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let act = try c.decode(AgentAppActionKind.self, forKey: .action)
        self.action = act
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? act.rawValue
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon)
        self.tintHex = try c.decodeIfPresent(String.self, forKey: .tintHex)
        self.prominent = try c.decodeIfPresent(Bool.self, forKey: .prominent) ?? false
        self.shape = try c.decodeIfPresent(String.self, forKey: .shape).flatMap(PhoneHomeModuleShape.init(rawValue:))
    }
}

public struct AgentPhoneChromeSpec: Codable, Hashable, Sendable {
    public var homeTitle: String?
    public var toolbarActions: [AgentAppActionKind]?
    public var quickActionButtons: [AgentQuickActionButtonSpec]?

    public init(
        homeTitle: String? = nil,
        toolbarActions: [AgentAppActionKind]? = nil,
        quickActionButtons: [AgentQuickActionButtonSpec]? = nil
    ) {
        self.homeTitle = homeTitle
        self.toolbarActions = toolbarActions
        self.quickActionButtons = quickActionButtons
    }
}

// MARK: - 3. Agent 自定义卡片组件（可插入首页任意位置、支持全宽或双列并排）

public enum AgentCustomCardTemplate: String, Codable, CaseIterable, Sendable, Identifiable {
    case note
    case metrics
    case checklist
    case progress
    case actionLauncher

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = AgentCustomCardTemplate(rawValue: try c.decode(String.self)) ?? .note
    }
}

public struct AgentCustomCardItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var value: String?
    public var icon: String?
    public var done: Bool?
    public var action: AgentAppActionKind?
    public var tintHex: String?

    public init(
        id: String = UUID().uuidString,
        label: String,
        value: String? = nil,
        icon: String? = nil,
        done: Bool? = nil,
        action: AgentAppActionKind? = nil,
        tintHex: String? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.icon = icon
        self.done = done
        self.action = action
        self.tintHex = tintHex
    }

    enum CodingKeys: String, CodingKey {
        case id, label, value, icon, done, action, tintHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lbl = try c.decode(String.self, forKey: .label)
        self.label = lbl
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? "\(lbl)-\(UUID().uuidString.prefix(6))"
        self.value = try c.decodeIfPresent(String.self, forKey: .value)
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon)
        self.done = try c.decodeIfPresent(Bool.self, forKey: .done)
        self.action = try c.decodeIfPresent(AgentAppActionKind.self, forKey: .action)
        self.tintHex = try c.decodeIfPresent(String.self, forKey: .tintHex)
    }
}

public struct AgentCustomCardSpec: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var template: AgentCustomCardTemplate
    public var title: String
    public var subtitle: String?
    public var badge: String?
    public var icon: String?
    public var accentHex: String?
    public var backgroundHex: String?
    public var progressValue: Double?
    public var items: [AgentCustomCardItem]

    public init(
        id: String,
        template: AgentCustomCardTemplate = .note,
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        icon: String? = nil,
        accentHex: String? = nil,
        backgroundHex: String? = nil,
        progressValue: Double? = nil,
        items: [AgentCustomCardItem] = []
    ) {
        self.id = id
        self.template = template
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.icon = icon
        self.accentHex = accentHex
        self.backgroundHex = backgroundHex
        self.progressValue = progressValue
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id, template, title, subtitle, badge, icon, accentHex, backgroundHex, progressValue, items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.template = try c.decodeIfPresent(AgentCustomCardTemplate.self, forKey: .template) ?? .note
        self.title = try c.decode(String.self, forKey: .title)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge)
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon)
        self.accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        self.backgroundHex = try c.decodeIfPresent(String.self, forKey: .backgroundHex)
        self.progressValue = try c.decodeIfPresent(Double.self, forKey: .progressValue)
        self.items = try c.decodeIfPresent([AgentCustomCardItem].self, forKey: .items) ?? []
    }
}

// MARK: - 4. 首页模块与 Apple Watch 布局规范（支持细粒度子元素隐藏与双列网格）

public enum PhoneHomeModuleKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case greetingHeader
    case weatherPawTip
    case agentBriefing
    case todayProgressHero
    case quickActions
    case standalonePotty
    case weeklyOverviewMini
    case dogProfileMini
    case footprintsMini
    case recentWalks
    case customCard

    public var id: String { rawValue }

    public static var builtinCases: [PhoneHomeModuleKind] {
        allCases.filter { $0 != .customCard }
    }

    public var displayName: String {
        switch self {
        case .greetingHeader: "温馨时段问候"
        case .weatherPawTip: "Apple 天气与护爪提示"
        case .agentBriefing: "Agent 每日贴士卡"
        case .todayProgressHero: "今日遛狗进度圆环卡"
        case .quickActions: "开始遛狗与随手记按钮"
        case .standalonePotty: "今日在家/阳台排泄记录"
        case .weeklyOverviewMini: "本周遛狗迷你趋势卡"
        case .dogProfileMini: "狗狗体态与社会化快览卡"
        case .footprintsMini: "足迹与常住地快览卡"
        case .recentWalks: "遛狗时间线"
        case .customCard: "Agent 自定义卡片"
        }
    }
}

public enum PhoneHomeModuleShape: String, Codable, CaseIterable, Sendable, Identifiable {
    case rounded, square, capsule, chamfered

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .rounded: "圆角"
        case .square: "直角"
        case .capsule: "胶囊"
        case .chamfered: "切角"
        }
    }
}

public struct PhoneHomeModuleConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: String {
        kind == .customCard ? "custom:\(customCardID ?? "")" : kind.rawValue
    }
    public var kind: PhoneHomeModuleKind
    public var enabled: Bool
    public var customTitle: String?
    /// 保留旧版样式字符串，手动导入仅接受 standard / compact / hero / minimal。
    public var styleVariant: String?
    /// 栅格列宽：`1` 表示半宽（相邻两个 `columnSpan == 1` 的模块自动横向双列并排），`2` 或 `nil` 表示全宽。
    public var columnSpan: Int?
    /// 隐藏模块内部的子元素（如 `"ringGauge"`、`"pottyPills"`、`"themeBadge"`、`"watchBadge"`、`"sourceBadge"` 等）。
    public var hiddenElements: [String]?
    /// 限制列表型模块（如 `recentWalks`）在首页展示的最大条数。
    public var maxItems: Int?
    /// 当 `kind == .customCard` 时指向 `AgentUILayoutSpec.customCards` 中对应卡片的 `id`。
    public var customCardID: String?
    /// 未指定时沿用主题的卡片外形。
    public var shape: PhoneHomeModuleShape?

    public init(
        kind: PhoneHomeModuleKind,
        enabled: Bool = true,
        customTitle: String? = nil,
        styleVariant: String? = nil,
        columnSpan: Int? = nil,
        hiddenElements: [String]? = nil,
        maxItems: Int? = nil,
        customCardID: String? = nil,
        shape: PhoneHomeModuleShape? = nil
    ) {
        self.kind = kind
        self.enabled = enabled
        self.customTitle = customTitle
        self.styleVariant = styleVariant
        self.columnSpan = columnSpan
        self.hiddenElements = hiddenElements
        self.maxItems = maxItems
        self.customCardID = customCardID
        self.shape = shape
    }

    public func isElementHidden(_ name: String) -> Bool {
        hiddenElements?.contains(name) == true
    }

    /// 首页与导入预览共用。先由调用者按数据可用性筛选，再将相邻的两个半宽模块放在同一行。
    public static func packedRows(_ modules: [Self], allowsTwoColumns: Bool = true) -> [[Self]] {
        var rows: [[Self]] = []
        for module in modules where module.enabled {
            if allowsTwoColumns, module.columnSpan == 1, let prior = rows.last,
               prior.count == 1, prior.first?.columnSpan == 1 {
                rows[rows.count - 1].append(module)
            } else {
                rows.append([module])
            }
        }
        return rows
    }
}

public enum WatchQuickButtonKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case pee
    case poop
    case social
    case water

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pee: "尿尿"
        case .poop: "便便"
        case .social: "社会化"
        case .water: "喝水"
        }
    }
}

public enum WatchMetricKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case duration
    case distance
    case puppyCap
    case heartRate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .duration: "遛狗时长"
        case .distance: "步行距离"
        case .puppyCap: "幼犬上限进度"
        case .heartRate: "人端心率"
        }
    }
}

public enum WatchPageKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case controls
    case quickLog
    case status

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .controls: "控制屏"
        case .quickLog: "打点屏"
        case .status: "状态屏"
        }
    }
}

public struct WatchLayoutSpec: Codable, Hashable, Sendable {
    /// 遛狗中默认停留页索引（对应 `effectivePageOrder` 下标，默认 1 = 打点屏）。
    public var defaultActivePage: Int
    public var quickButtons: [WatchQuickButtonKind]
    /// 手表「社会化打点」置顶展示的项目名（Agent 可根据未达标项自动动态编排）
    public var quickSocialTitles: [String]
    public var primaryMetrics: [WatchMetricKind]
    /// 手表待机页的一行简短贴士（可由 Agent 动态更新，如“今天还差 10 分钟”）
    public var idleTipText: String?
    /// Agent 可为手表定制主色、待机标题、按钮文案与页面顺序
    public var accentHex: String?
    public var backgroundHex: String?
    public var pageOrder: [WatchPageKind]?
    public var buttonLabels: [String: String]?
    public var idleHeadline: String?
    public var showIdleTip: Bool?
    public var compactMetrics: Bool?

    public init(
        defaultActivePage: Int = 1,
        quickButtons: [WatchQuickButtonKind] = [.pee, .poop, .social],
        quickSocialTitles: [String] = SocializationCatalog.watchQuickTitles,
        primaryMetrics: [WatchMetricKind] = [.duration, .distance, .puppyCap],
        idleTipText: String? = nil,
        accentHex: String? = nil,
        backgroundHex: String? = nil,
        pageOrder: [WatchPageKind]? = nil,
        buttonLabels: [String: String]? = nil,
        idleHeadline: String? = nil,
        showIdleTip: Bool? = nil,
        compactMetrics: Bool? = nil
    ) {
        self.defaultActivePage = min(max(defaultActivePage, 0), 2)
        self.quickButtons = quickButtons
        self.quickSocialTitles = quickSocialTitles
        self.primaryMetrics = primaryMetrics
        self.idleTipText = idleTipText
        self.accentHex = accentHex
        self.backgroundHex = backgroundHex
        self.pageOrder = pageOrder
        self.buttonLabels = buttonLabels
        self.idleHeadline = idleHeadline
        self.showIdleTip = showIdleTip
        self.compactMetrics = compactMetrics
    }

    public var effectivePageOrder: [WatchPageKind] {
        guard let order = pageOrder, !order.isEmpty else {
            return [.controls, .quickLog, .status]
        }
        return order
    }

    public func label(for button: WatchQuickButtonKind) -> String {
        if let custom = buttonLabels?[button.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return button.displayName
    }

    enum CodingKeys: String, CodingKey {
        case defaultActivePage, quickButtons, quickSocialTitles, primaryMetrics, idleTipText
        case accentHex, backgroundHex, pageOrder, buttonLabels, idleHeadline, showIdleTip, compactMetrics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let page = try c.decodeIfPresent(Int.self, forKey: .defaultActivePage) ?? 1
        self.defaultActivePage = min(max(page, 0), 2)
        let rawButtons = (try? c.decodeIfPresent([String].self, forKey: .quickButtons)) ?? nil
        self.quickButtons = rawButtons?.compactMap(WatchQuickButtonKind.init(rawValue:)) ?? [.pee, .poop, .social]
        self.quickSocialTitles = (try? c.decodeIfPresent([String].self, forKey: .quickSocialTitles)) ?? SocializationCatalog.watchQuickTitles
        let rawMetrics = (try? c.decodeIfPresent([String].self, forKey: .primaryMetrics)) ?? nil
        self.primaryMetrics = rawMetrics?.compactMap(WatchMetricKind.init(rawValue:)) ?? [.duration, .distance, .puppyCap]
        self.idleTipText = try c.decodeIfPresent(String.self, forKey: .idleTipText)
        self.accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        self.backgroundHex = try c.decodeIfPresent(String.self, forKey: .backgroundHex)
        if let rawPages = (try? c.decodeIfPresent([String].self, forKey: .pageOrder)) ?? nil {
            let mapped = rawPages.compactMap(WatchPageKind.init(rawValue:))
            self.pageOrder = mapped.isEmpty ? nil : mapped
        } else {
            self.pageOrder = nil
        }
        self.buttonLabels = try c.decodeIfPresent([String: String].self, forKey: .buttonLabels)
        self.idleHeadline = try c.decodeIfPresent(String.self, forKey: .idleHeadline)
        self.showIdleTip = try c.decodeIfPresent(Bool.self, forKey: .showIdleTip)
        self.compactMetrics = try c.decodeIfPresent(Bool.self, forKey: .compactMetrics)
    }
}

public struct AgentBriefingCardData: Codable, Hashable, Sendable {
    public var title: String
    public var message: String
    public var badge: String?
    public var updatedBy: String
    public var updatedAt: Date

    public init(
        title: String,
        message: String,
        badge: String? = nil,
        updatedBy: String = "Agent",
        updatedAt: Date = .now
    ) {
        self.title = title
        self.message = message
        self.badge = badge
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }
}

/// Agent 对 App 界面的控制权限等级（纯数据声明式协议，随时可一键撤销或恢复默认）。
public enum AgentUIAuthorityMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case readOnly
    case approvalRequired
    case fullAuto

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: "仅读数据（禁止改界面）"
        case .approvalRequired: "草案审批（推荐：预览确认后生效）"
        case .fullAuto: "最高权限托管（自动实时应用 Agent 设计）"
        }
    }

    public var shortName: String {
        switch self {
        case .readOnly: "仅读"
        case .approvalRequired: "审批生效"
        case .fullAuto: "最高权限自动生效"
        }
    }

    public var detailText: String {
        switch self {
        case .readOnly:
            return "Agent 仅能读取脱敏数据，不能向 App 提交或更改主题与布局。"
        case .approvalRequired:
            return "Agent 拥有完整样式、元素与位置设计能力，提交草案后由你在 App 内预览差异并一键应用。"
        case .fullAuto:
            return "将当前同步目录中的 Agent 设为你的专属 UI 设计师：每当 Agent 提交新版 ui_layout 方案，App 回到前台时自动保存上一版快照并立即同步到手机与手表（随时可一键撤销）。"
        }
    }
}

/// 手机 + 手表统一声明式界面布局规范（v2.0 全权限设计 DSL，完全兼容 v1.0）。
public struct AgentUILayoutSpec: Codable, Hashable, Sendable {
    public var schemaVersion: String
    public var theme: AppThemePreset
    public var customAccentHex: String?
    public var cornerStyle: CardCornerStyle
    public var customGreeting: String?
    public var agentBriefing: AgentBriefingCardData?
    public var phoneHomeModules: [PhoneHomeModuleConfig]
    public var watchLayout: WatchLayoutSpec
    public var updatedAt: Date

    // v2.0 全权限设计扩展字段（均可选，向后兼容 v1 JSON）
    public var designedBy: String?
    public var themeTokens: AgentThemeTokens?
    public var navigationTabs: [AgentTabConfig]?
    public var defaultTab: AppTabKind?
    public var phoneChrome: AgentPhoneChromeSpec?
    public var customCards: [AgentCustomCardSpec]?

    public init(
        schemaVersion: String = "2.0",
        theme: AppThemePreset = .sunlitMeadow,
        customAccentHex: String? = nil,
        cornerStyle: CardCornerStyle = .cozy,
        customGreeting: String? = nil,
        agentBriefing: AgentBriefingCardData? = nil,
        phoneHomeModules: [PhoneHomeModuleConfig] = AgentUILayoutSpec.defaultPhoneModules,
        watchLayout: WatchLayoutSpec = WatchLayoutSpec(),
        updatedAt: Date = .now,
        designedBy: String? = nil,
        themeTokens: AgentThemeTokens? = nil,
        navigationTabs: [AgentTabConfig]? = nil,
        defaultTab: AppTabKind? = nil,
        phoneChrome: AgentPhoneChromeSpec? = nil,
        customCards: [AgentCustomCardSpec]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.theme = theme
        self.customAccentHex = customAccentHex
        self.cornerStyle = cornerStyle
        self.customGreeting = customGreeting
        self.agentBriefing = agentBriefing
        self.phoneHomeModules = phoneHomeModules
        self.watchLayout = watchLayout
        self.updatedAt = updatedAt
        self.designedBy = designedBy
        self.themeTokens = themeTokens
        self.navigationTabs = navigationTabs
        self.defaultTab = defaultTab
        self.phoneChrome = phoneChrome
        self.customCards = customCards
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, theme, customAccentHex, cornerStyle, customGreeting, agentBriefing, phoneHomeModules, watchLayout, updatedAt
        case designedBy, themeTokens, navigationTabs, defaultTab, phoneChrome, customCards
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(String.self, forKey: .schemaVersion) ?? DogWalkSchema.version
        self.theme = try c.decodeIfPresent(AppThemePreset.self, forKey: .theme) ?? .sunlitMeadow
        self.customAccentHex = try c.decodeIfPresent(String.self, forKey: .customAccentHex)
        self.cornerStyle = try c.decodeIfPresent(CardCornerStyle.self, forKey: .cornerStyle) ?? .cozy
        self.customGreeting = try c.decodeIfPresent(String.self, forKey: .customGreeting)
        self.agentBriefing = try c.decodeIfPresent(AgentBriefingCardData.self, forKey: .agentBriefing)
        if let rawModules = try? c.decodeIfPresent([RawModule].self, forKey: .phoneHomeModules) {
            self.phoneHomeModules = rawModules.compactMap { raw in
                guard let kind = PhoneHomeModuleKind(rawValue: raw.kind) else { return nil }
                return PhoneHomeModuleConfig(
                    kind: kind,
                    enabled: raw.enabled,
                    customTitle: raw.customTitle,
                    styleVariant: raw.styleVariant,
                    columnSpan: raw.columnSpan,
                    hiddenElements: raw.hiddenElements,
                    maxItems: raw.maxItems,
                    customCardID: raw.customCardID,
                    shape: raw.shape.flatMap(PhoneHomeModuleShape.init(rawValue:))
                )
            }
        } else {
            self.phoneHomeModules = Self.defaultPhoneModules
        }
        self.watchLayout = try c.decodeIfPresent(WatchLayoutSpec.self, forKey: .watchLayout) ?? WatchLayoutSpec()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        self.designedBy = try c.decodeIfPresent(String.self, forKey: .designedBy)
        self.themeTokens = try c.decodeIfPresent(AgentThemeTokens.self, forKey: .themeTokens)
        self.navigationTabs = try? c.decodeIfPresent([AgentTabConfig].self, forKey: .navigationTabs)
        self.defaultTab = try? c.decodeIfPresent(AppTabKind.self, forKey: .defaultTab)
        self.phoneChrome = try? c.decodeIfPresent(AgentPhoneChromeSpec.self, forKey: .phoneChrome)
        self.customCards = try? c.decodeIfPresent([AgentCustomCardSpec].self, forKey: .customCards)
    }

    private struct RawModule: Decodable {
        let kind: String
        let enabled: Bool
        let customTitle: String?
        let styleVariant: String?
        let columnSpan: Int?
        let hiddenElements: [String]?
        let maxItems: Int?
        let customCardID: String?
        let shape: String?
    }

    public static let defaultPhoneModules: [PhoneHomeModuleConfig] = [
        .init(kind: .greetingHeader, enabled: true),
        .init(kind: .weatherPawTip, enabled: true),
        .init(kind: .agentBriefing, enabled: true),
        .init(kind: .todayProgressHero, enabled: true),
        .init(kind: .quickActions, enabled: true),
        .init(kind: .standalonePotty, enabled: true),
        .init(kind: .weeklyOverviewMini, enabled: true),
        .init(kind: .dogProfileMini, enabled: false),
        .init(kind: .footprintsMini, enabled: false),
        .init(kind: .recentWalks, enabled: true)
    ]

    public static let defaultTabs: [AgentTabConfig] = AppTabKind.allCases.map {
        AgentTabConfig(kind: $0, enabled: true)
    }

    public var effectiveNavigationTabs: [AgentTabConfig] {
        guard let tabs = navigationTabs, !tabs.isEmpty else {
            return Self.defaultTabs
        }
        return tabs
    }

    public static let `default` = AgentUILayoutSpec()

    /// 校验与净化外部 Agent 草案：补齐缺失模块、验证所有色值、保证「设置」Tab 永不被隐藏锁死、限制文本与数量上限。
    public func sanitized() -> AgentUILayoutSpec {
        var copy = self

        // 1. 校验自定义强调色与完整 Design Tokens
        copy.customAccentHex = AgentThemeTokens.normalizeHex(copy.customAccentHex)
        if let tokens = copy.themeTokens {
            copy.themeTokens = tokens.sanitized()
        }
        if let designer = copy.designedBy {
            let trimmed = designer.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.designedBy = trimmed.isEmpty ? nil : String(trimmed.prefix(32))
        }

        // 2. 裁剪外部文本长度
        if let greeting = copy.customGreeting {
            let trimmed = greeting.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.customGreeting = trimmed.isEmpty ? nil : String(trimmed.prefix(60))
        }
        if var briefing = copy.agentBriefing {
            let title = briefing.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = briefing.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty || message.isEmpty {
                copy.agentBriefing = nil
            } else {
                briefing.title = String(title.prefix(60))
                briefing.message = String(message.prefix(280))
                if let badge = briefing.badge {
                    let b = badge.trimmingCharacters(in: .whitespacesAndNewlines)
                    briefing.badge = b.isEmpty ? nil : String(b.prefix(20))
                }
                briefing.updatedBy = String(briefing.updatedBy.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
                copy.agentBriefing = briefing
            }
        }

        // 3. 净化自定义卡片列表（最多 8 张，ID 唯一）
        var validCustomCardIDs = Set<String>()
        if let rawCards = copy.customCards {
            var cleanedCards: [AgentCustomCardSpec] = []
            for card in rawCards {
                let cid = card.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cid.isEmpty, !title.isEmpty, validCustomCardIDs.insert(cid).inserted else { continue }
                let cleanedItems: [AgentCustomCardItem] = card.items.prefix(8).compactMap { item in
                    let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty else { return nil }
                    return AgentCustomCardItem(
                        id: item.id,
                        label: String(label.prefix(40)),
                        value: item.value.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : String(t.prefix(30)) },
                        icon: Self.sanitizeSymbolName(item.icon),
                        done: item.done,
                        action: item.action,
                        tintHex: AgentThemeTokens.normalizeHex(item.tintHex)
                    )
                }
                let progress: Double? = card.progressValue.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
                cleanedCards.append(AgentCustomCardSpec(
                    id: String(cid.prefix(40)),
                    template: card.template,
                    title: String(title.prefix(40)),
                    subtitle: card.subtitle.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : String(t.prefix(160)) },
                    badge: card.badge.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : String(t.prefix(20)) },
                    icon: Self.sanitizeSymbolName(card.icon),
                    accentHex: AgentThemeTokens.normalizeHex(card.accentHex),
                    backgroundHex: AgentThemeTokens.normalizeHex(card.backgroundHex),
                    progressValue: progress,
                    items: cleanedItems
                ))
                if cleanedCards.count >= 8 { break }
            }
            copy.customCards = cleanedCards.isEmpty ? nil : cleanedCards
        }

        // 4. iPhone 首页模块去重并补齐缺失内置项（允许最多 8 张 customCard 穿插任意位置）
        var seenBuiltins = Set<PhoneHomeModuleKind>()
        var seenCustomIDs = Set<String>()
        var normalizedModules: [PhoneHomeModuleConfig] = []
        for var item in copy.phoneHomeModules {
            if let ct = item.customTitle {
                let t = ct.trimmingCharacters(in: .whitespacesAndNewlines)
                item.customTitle = t.isEmpty ? nil : String(t.prefix(32))
            }
            if let span = item.columnSpan {
                item.columnSpan = (span == 1) ? 1 : 2
            }
            if let maxI = item.maxItems {
                item.maxItems = min(max(maxI, 1), 100)
            }
            if item.kind == .quickActions {
                item.enabled = true
                item.hiddenElements?.removeAll { $0 == "startWalk" }
            }
            if item.kind == .customCard {
                guard let cid = item.customCardID, validCustomCardIDs.contains(cid), seenCustomIDs.insert(cid).inserted else {
                    continue
                }
                normalizedModules.append(item)
            } else if seenBuiltins.insert(item.kind).inserted {
                normalizedModules.append(item)
            }
        }
        // 自动插入尚未挂入模块列表的 customCards（避免 Agent 写了 customCards 却漏挂 phoneHomeModules）
        for card in copy.customCards ?? [] where !seenCustomIDs.contains(card.id) {
            seenCustomIDs.insert(card.id)
            normalizedModules.insert(PhoneHomeModuleConfig(kind: .customCard, enabled: true, customCardID: card.id), at: min(2, normalizedModules.count))
        }
        for fallback in Self.defaultPhoneModules where !seenBuiltins.contains(fallback.kind) {
            normalizedModules.append(fallback)
        }
        copy.phoneHomeModules = normalizedModules

        // 5. 底部 Tab 去重，始终可进入遛狗与设置，方便开始记录或撤销布局。
        if let rawTabs = copy.navigationTabs {
            var seenTabs = Set<AppTabKind>()
            var cleanedTabs: [AgentTabConfig] = []
            for var tab in rawTabs where seenTabs.insert(tab.kind).inserted {
                if tab.kind == .settings || tab.kind == .walks { tab.enabled = true }
                if let ct = tab.customTitle {
                    let t = ct.trimmingCharacters(in: .whitespacesAndNewlines)
                    tab.customTitle = t.isEmpty ? nil : String(t.prefix(12))
                }
                tab.customSymbol = Self.sanitizeSymbolName(tab.customSymbol)
                cleanedTabs.append(tab)
            }
            for fallback in Self.defaultTabs where !seenTabs.contains(fallback.kind) {
                cleanedTabs.append(fallback)
            }
            copy.navigationTabs = cleanedTabs
        }
        if let defTab = copy.defaultTab {
            let enabledTabs = Set(copy.effectiveNavigationTabs.filter(\.enabled).map(\.kind))
            if !enabledTabs.contains(defTab) {
                copy.defaultTab = copy.effectiveNavigationTabs.first(where: \.enabled)?.kind ?? .walks
            }
        }

        // 6. 手机顶部标题、工具栏与快捷操作区
        if var chrome = copy.phoneChrome {
            if let ht = chrome.homeTitle {
                let t = ht.trimmingCharacters(in: .whitespacesAndNewlines)
                chrome.homeTitle = t.isEmpty ? nil : String(t.prefix(18))
            }
            if let tb = chrome.toolbarActions {
                var seen = Set<AgentAppActionKind>()
                let unique = Array(tb.filter { seen.insert($0).inserted }.prefix(4))
                chrome.toolbarActions = unique.isEmpty ? nil : unique
            }
            if let qa = chrome.quickActionButtons {
                var visible = Array(qa.prefix(6))
                if !visible.isEmpty, !visible.contains(where: { $0.action == .startWalk }) {
                    // 自定义按钮替换系统快捷区，须为开始/返回正在进行的遛狗保留入口。
                    let start = qa.first(where: { $0.action == .startWalk }) ??
                        AgentQuickActionButtonSpec(id: "startWalk", action: .startWalk, prominent: true)
                    // 保留原按钮顺序，主按钮由首页的突出操作区优先展示。
                    if visible.count == 6 { visible.removeLast() }
                    visible.append(start)
                }
                var ids = Set<String>()
                let cleaned: [AgentQuickActionButtonSpec] = visible.prefix(6).map { btn in
                    var id = btn.id
                    while !ids.insert(id).inserted { id += "-" }
                    return AgentQuickActionButtonSpec(
                        id: id,
                        action: btn.action,
                        title: btn.title.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : String(t.prefix(20)) },
                        icon: Self.sanitizeSymbolName(btn.icon),
                        tintHex: AgentThemeTokens.normalizeHex(btn.tintHex),
                        prominent: btn.prominent,
                        shape: btn.shape
                    )
                }
                chrome.quickActionButtons = cleaned.isEmpty ? nil : cleaned
            }
            copy.phoneChrome = chrome
        }

        // 7. Watch 全权限布局与主题净化
        var seenButtons = Set<WatchQuickButtonKind>()
        let uniqueButtons = copy.watchLayout.quickButtons.filter { seenButtons.insert($0).inserted }
        copy.watchLayout.quickButtons = uniqueButtons.isEmpty ? [.pee, .poop, .social] : uniqueButtons

        var seenMetrics = Set<WatchMetricKind>()
        let uniqueMetrics = copy.watchLayout.primaryMetrics.filter { seenMetrics.insert($0).inserted }
        copy.watchLayout.primaryMetrics = uniqueMetrics.isEmpty ? [.duration, .distance, .puppyCap] : uniqueMetrics

        var seenTitles = Set<String>()
        let uniqueTitles = copy.watchLayout.quickSocialTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenTitles.insert($0).inserted }
            .prefix(20)
            .map { String($0.prefix(30)) }
        copy.watchLayout.quickSocialTitles = uniqueTitles.isEmpty ? SocializationCatalog.watchQuickTitles : Array(uniqueTitles)

        if let tip = copy.watchLayout.idleTipText {
            let trimmed = tip.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.watchLayout.idleTipText = trimmed.isEmpty ? nil : String(trimmed.prefix(50))
        }
        if let headline = copy.watchLayout.idleHeadline {
            let trimmed = headline.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.watchLayout.idleHeadline = trimmed.isEmpty ? nil : String(trimmed.prefix(20))
        }
        copy.watchLayout.accentHex = AgentThemeTokens.normalizeHex(copy.watchLayout.accentHex)
        copy.watchLayout.backgroundHex = AgentThemeTokens.normalizeHex(copy.watchLayout.backgroundHex)
        if let rawPages = copy.watchLayout.pageOrder {
            var seenPages = Set<WatchPageKind>()
            let uniquePages = rawPages.filter { seenPages.insert($0).inserted }
            // 始终保留 controls 页作为暂停/结束保险丝
            if !uniquePages.isEmpty {
                var finalPages = uniquePages
                if !finalPages.contains(.controls) {
                    finalPages.insert(.controls, at: 0)
                }
                copy.watchLayout.pageOrder = finalPages
            } else {
                copy.watchLayout.pageOrder = nil
            }
        }
        if let rawLabels = copy.watchLayout.buttonLabels {
            var cleanedLabels: [String: String] = [:]
            for (k, v) in rawLabels where WatchQuickButtonKind(rawValue: k) != nil {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { cleanedLabels[k] = String(t.prefix(8)) }
            }
            copy.watchLayout.buttonLabels = cleanedLabels.isEmpty ? nil : cleanedLabels
        }
        let maxPageIdx = max(0, copy.watchLayout.effectivePageOrder.count - 1)
        copy.watchLayout.defaultActivePage = min(max(copy.watchLayout.defaultActivePage, 0), maxPageIdx)
        return copy
    }

    private static func sanitizeSymbolName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._"))
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
}

// MARK: - 5. Apple 健康训练写入模式（护 VO2 Max 开关）

public enum HealthKitWorkoutWriteMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case otherProtectVO2
    case outdoorWalking
    case localOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .otherProtectVO2: "其他体能训练（默认）"
        case .outdoorWalking: "户外步行"
        case .localOnly: "不写入 Apple 健康"
        }
    }

    public var shortName: String {
        switch self {
        case .otherProtectVO2: "其他体能训练"
        case .outdoorWalking: "户外步行"
        case .localOnly: "不写 Apple 健康"
        }
    }

    public var explanation: String {
        switch self {
        case .otherProtectVO2:
            "经授权后，将散步作为「其他体能训练」写入 Apple 健康。活动圆环和有氧适能估算由系统决定。"
        case .outdoorWalking:
            "写入 Apple 健康的「户外步行」：适合快走遛狗或希望合并统计所有户外步行配速的场景。"
        case .localOnly:
            "不向 Apple 健康写入训练。普通遛狗记录仍使用你的 iCloud 同步设置。"
        }
    }
}
