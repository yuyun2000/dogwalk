import Foundation

/// 将粘贴的简版配色和旧版布局转换为增量修改。这里的容错规则不参与备份、同步或自动采纳。
enum PastedLayoutPatch {
    typealias Object = [String: Any]
    private typealias Problem = AgentLayoutParseError

    static func parse(_ root: Object, mergingOnto base: AgentUILayoutSpec) throws -> ParsedAgentLayoutResult {
        var input = try fields(root, at: "JSON")
        let author = (input.removeValue(forKey: "proposedBy") ?? input.removeValue(forKey: "designedBy")) as? String
        var note = input.removeValue(forKey: "reason") as? String
        if let wrapped = input["uiLayout"] ?? input["layout"] {
            note = input["text"] as? String ?? note
            input = try fields(wrapped, at: "uiLayout")
        }
        let name = (author ?? input["designedBy"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let designer = name.isEmpty ? "AI 助手" : String(name.prefix(32))
        for key in ["schemaVersion", "updatedAt", "designedBy", "proposedBy", "reason"] { input[key] = nil }

        // 旧版提示词把 text 用作提案说明，简版配色则用来指定文字色。
        if input["themeTokens"] != nil, let text = input["text"] as? String, !text.hasPrefix("#"),
           AgentThemeTokens.normalizeHex(text) == nil {
            note = text
            input["text"] = nil
        }
        try expandShortTheme(&input, base: base)
        try expandFlatFields(&input)
        // 部分模型会将 compactMetrics 误解为指标列表。手表只支持整页统一紧凑显示。
        if var watch = input["watchLayout"] as? Object, let metrics = watch["compactMetrics"] as? [String] {
            for (index, metric) in metrics.enumerated() {
                _ = try choice(metric, WatchMetricKind.self, "watchLayout.compactMetrics[\(index)]")
            }
            watch["compactMetrics"] = !metrics.isEmpty
            input["watchLayout"] = watch
            let message = metrics.isEmpty ? "手表指标使用常规间距。" : "手表指标统一紧凑显示，保留原有或指定的指标。"
            note = [note, message].compactMap { $0 }.joined(separator: "\n")
        }
        let shortModules = input["modules"] != nil
        let shortTabs = input["tabs"] != nil
        try expandShortLayout(&input)
        guard !input.isEmpty else { throw Problem.unsupportedPayload }
        if var briefing = input["agentBriefing"] as? Object {
            // 旧提示词只要求 title / message / badge，缺失的审计信息由本机补齐。
            briefing["updatedBy"] = briefing["updatedBy"] ?? designer
            briefing["updatedAt"] = briefing["updatedAt"] ?? Date.now.ISO8601Format()
            input["agentBriefing"] = briefing
        }

        let patch = try validated(input, as: "layout", at: "")
        let data = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(base)
        guard var merged = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw Problem.invalidJSON("无法读取当前布局，请稍后重试。")
        }
        merge(patch, into: &merged)
        merged["schemaVersion"] = "2.0"
        let payload = try JSONSerialization.data(withJSONObject: merged)
        var decoded = try DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: payload)
        try decoded.preparePastedLayout(mergingOnto: base, changed: Set(patch.keys),
                                       shortModules: shortModules, shortTabs: shortTabs)
        decoded.designedBy = designer
        decoded.updatedAt = .now
        return ParsedAgentLayoutResult(
            layout: decoded.sanitized(),
            designerName: designer,
            summaryNote: note?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // 对象逐字段保留，包括同一套色板中未指定的颜色。数组仍表示整组替换。
    private static func merge(_ input: Object, into output: inout Object) {
        for (key, value) in input {
            if let patch = value as? Object, var current = output[key] as? Object {
                merge(patch, into: &current)
                output[key] = current
            } else {
                output[key] = value
            }
        }
    }

    private static func fields(_ raw: Any, at path: String) throws -> Object {
        guard let dict = raw as? Object else { throw Problem.invalidJSON("\(path) 需要用 { } 包住。") }
        var result: Object = [:]
        for (key, value) in dict where !(value is NSNull) {
            var parts = key.split(separator: "_")
            guard !parts.isEmpty else { throw Problem.unsupportedPayload }
            var normalized = String(parts.removeFirst())
            for part in parts {
                normalized += part == "id" ? "ID" : part.prefix(1).uppercased() + part.dropFirst()
            }
            try insert(value, key: normalized, into: &result)
        }
        return result
    }

    private static func insert(_ value: Any, key: String, into output: inout Object) throws {
        guard output[key] == nil else { throw Problem.invalidJSON("\(key) 出现多次，请只保留一种写法。") }
        output[key] = value
    }

    private static func expandFlatFields(_ input: inout Object) throws {
        let flatWatch = [
            "watchDefaultPage": "defaultActivePage", "watchQuickButtons": "quickButtons",
            "watchPrimaryMetrics": "primaryMetrics", "watchQuickSocialTitles": "quickSocialTitles",
            "watchIdleTip": "idleTipText", "watchAccentHex": "accentHex",
            "watchBackgroundHex": "backgroundHex", "watchPageOrder": "pageOrder",
            "watchButtonLabels": "buttonLabels", "watchIdleHeadline": "idleHeadline",
            "watchShowIdleTip": "showIdleTip", "watchCompactMetrics": "compactMetrics"
        ]
        let flatBriefing = ["briefingTitle": "title", "briefingMessage": "message", "briefingBadge": "badge"]
        for (name, keys) in [("watchLayout", flatWatch), ("agentBriefing", flatBriefing)] {
            var group = try fields(input[name] ?? Object(), at: name)
            for (flat, nested) in keys {
                if let value = input.removeValue(forKey: flat) { try insert(value, key: nested, into: &group) }
            }
            if !group.isEmpty { input[name] = group }
        }
    }

    /// 别名仅在手动导入时展开。没有给出的配置不进入补丁，不影响其他页面或手表。
    private static func expandShortLayout(_ input: inout Object) throws {
        for (source, target) in [("modules", "phoneHomeModules"), ("tabs", "navigationTabs")] {
            guard let value = input.removeValue(forKey: source) else { continue }
            guard let entries = value as? [Any] else { throw Problem.invalidJSON("\(source) 应为数组 [ ]。") }
            let alias = source == "modules"
                ? ["title": "customTitle", "style": "styleVariant", "span": "columnSpan",
                   "hide": "hiddenElements", "limit": "maxItems", "card": "customCardID"]
                : ["title": "customTitle", "icon": "customSymbol"]
            let expanded: [Object] = try entries.enumerated().map { index, entry in
                if let kind = entry as? String { return ["kind": kind] }
                var dict = try fields(entry, at: "\(source)[\(index)]")
                for (short, key) in alias {
                    if let field = dict.removeValue(forKey: short) {
                        try insert(field, key: key, into: &dict)
                    }
                }
                if source == "modules", dict["customCardID"] != nil, dict["kind"] == nil {
                    dict["kind"] = "customCard"
                }
                return dict
            }
            try insert(expanded, key: target, into: &input)
        }
        if let cards = input.removeValue(forKey: "cards") {
            try insert(cards, key: "customCards", into: &input)
        }
        var chrome = try fields(input["phoneChrome"] ?? Object(), at: "phoneChrome")
        for (short, key) in [("toolbar", "toolbarActions"), ("actions", "quickActionButtons"), ("homeTitle", "homeTitle")] {
            if let value = input.removeValue(forKey: short) {
                try insert(value, key: key, into: &chrome)
            }
        }
        if !chrome.isEmpty { input["phoneChrome"] = chrome }
    }

    private static let colorKeys = [
        "canvasHex", "canvasGradientEndHex", "cardHex", "innerChipHex", "cardBorderHex",
        "accentHex", "secondaryAccentHex", "primaryTextHex", "secondaryTextHex", "onAccentHex"
    ]
    private static let aliases: [String: String] = {
        var keys = [
            "bg": "canvasHex", "background": "canvasHex", "backgroundHex": "canvasHex", "backgroundColor": "canvasHex",
            "primary": "accentHex", "primaryColor": "accentHex", "accentColor": "accentHex",
            "cardColor": "cardHex", "textColor": "primaryTextHex", "text": "primaryTextHex",
            "主色": "accentHex", "主色调": "accentHex", "主题色": "accentHex", "强调色": "accentHex",
            "背景": "canvasHex", "背景色": "canvasHex", "卡片": "cardHex", "卡片色": "cardHex",
            "文字": "primaryTextHex", "文字色": "primaryTextHex", "正文色": "primaryTextHex"
        ]
        for key in colorKeys { keys[key] = key; keys[String(key.dropLast(3))] = key }
        return keys
    }()

    private static func expandShortTheme(_ input: inout Object, base: AgentUILayoutSpec) throws {
        if let nested = input["theme"] as? Object {
            input["theme"] = nil
            for (key, value) in try fields(nested, at: "theme") { try insert(value, key: key, into: &input) }
        }
        for key in ["colors", "palette", "配色"] {
            if let colors = input.removeValue(forKey: key) {
                for (name, value) in try fields(colors, at: key) { try insert(value, key: name, into: &input) }
            }
        }
        var tokens = try fields(input["themeTokens"] ?? Object(), at: "themeTokens")
        let shortKeys = [
            "name": "customThemeName", "themeName": "customThemeName", "主题名": "customThemeName",
            "主题名称": "customThemeName", "名称": "customThemeName", "light": "lightPalette", "dark": "darkPalette"
        ]
        let tokenKeys = keys["themeTokens"] ?? []
        let hasLight = input["light"] != nil || input["lightPalette"] != nil
        let hasDark = input["dark"] != nil || input["darkPalette"] != nil
        for key in tokenKeys.union(shortKeys.keys) {
            if let value = input.removeValue(forKey: key) {
                try insert(value, key: shortKeys[key] ?? key, into: &tokens)
            }
        }
        var colors: Object = [:]
        for (key, colorKey) in aliases {
            if let value = input.removeValue(forKey: key) {
                try insert(value, key: colorKey, into: &colors)
            }
        }
        if !colors.isEmpty {
            let dual = hasDark || hasLight
            let appearance = (tokens["appearance"] as? String)?.lowercased()
            let background = colors["canvasHex"] ?? colors["cardHex"]
            let inferredDark = background.map(isDarkBackground) ?? false
            let dark = !dual && (appearance == "dark" || (appearance == nil && inferredDark))
            try insert(colors, key: dark ? "darkPalette" : "lightPalette", into: &tokens)
            if !dual, appearance == nil, background != nil {
                tokens["appearance"] = dark ? "dark" : "light"
            } else if !dual, appearance != "light", appearance != "dark",
                      tokens["darkPalette"] == nil, base.themeTokens?.darkPalette != nil {
                // 只改强调色时保留明暗偏好。有独立暗色板时也要覆盖，避免在深色界面看不到改动。
                tokens["darkPalette"] = colors
            }
            if let title = input["theme"] as? String, AppThemePreset(rawValue: title) == nil, tokens["customThemeName"] == nil {
                tokens["customThemeName"] = input.removeValue(forKey: "theme")
            }
        }
        if hasDark, tokens["appearance"] == nil { tokens["appearance"] = "system" }
        if hasLight, tokens["appearance"] == nil { tokens["appearance"] = "light" }
        if Set(tokens.keys) == ["customThemeName"], input.isEmpty { throw Problem.unsupportedPayload }
        if !tokens.isEmpty { input["themeTokens"] = tokens }
    }

    /// 依据 sRGB 相对亮度选取系统控件的明暗外观。输入的颜色本身保持不变。
    private static func isDarkBackground(_ value: Any) -> Bool {
        guard let hex = try? color(value, "background"), let rgb = UInt32(hex.dropFirst(), radix: 16) else { return false }
        func linear(_ shift: Int) -> Double {
            let n = Double(rgb >> shift & 255) / 255
            return n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0) < 0.18
    }

    // 持久化解码器为旧版数据做了宽松回退。在手动预览前校验传入的字段，避免拼写错误变成默认操作或清空布局。
    private static let keys: [String: Set<String>] = [
        "layout": ["theme", "customAccentHex", "cornerStyle", "customGreeting", "agentBriefing", "phoneHomeModules",
                   "watchLayout", "themeTokens", "navigationTabs", "defaultTab", "phoneChrome", "customCards"],
        "themeTokens": ["customThemeName", "appearance", "surfaceStyle", "typography", "density", "cardCornerRadius",
                        "shadowIntensity", "lightPalette", "darkPalette"],
        "lightPalette": Set(colorKeys), "darkPalette": Set(colorKeys),
        "watchLayout": ["defaultActivePage", "quickButtons", "quickSocialTitles", "primaryMetrics", "idleTipText",
                        "accentHex", "backgroundHex", "pageOrder", "buttonLabels", "idleHeadline", "showIdleTip", "compactMetrics"],
        "buttonLabels": Set(WatchQuickButtonKind.allCases.map(\.rawValue)),
        "agentBriefing": ["title", "message", "badge", "updatedBy", "updatedAt"],
        "phoneChrome": ["homeTitle", "toolbarActions", "quickActionButtons"],
        "quickActionButtons": ["id", "action", "title", "icon", "tintHex", "prominent", "shape"],
        "navigationTabs": ["kind", "enabled", "customTitle", "customSymbol"],
        "phoneHomeModules": ["kind", "enabled", "customTitle", "styleVariant", "columnSpan", "hiddenElements", "maxItems", "customCardID", "shape"],
        "customCards": ["id", "template", "title", "subtitle", "badge", "icon", "accentHex", "backgroundHex", "progressValue", "items"],
        "items": ["id", "label", "value", "icon", "done", "action", "tintHex"]
    ]

    private static func validated(_ value: Any, as group: String, at path: String) throws -> Object {
        let object = try fields(value, at: path)
        guard !object.isEmpty else { throw Problem.invalidJSON("\(path) 里还没有可用的设置。") }
        var output: Object = [:]
        for (rawKey, rawValue) in object {
            let key = group.hasSuffix("Palette") ? aliases[rawKey] ?? rawKey : rawKey
            let field = path.isEmpty ? key : "\(path).\(key)"
            guard keys[group]?.contains(key) == true else {
                throw Problem.invalidJSON("不支持字段 \(field.prefix(100))，请按设计指南更名或移除。")
            }
            let newValue: Any
            switch key {
            case "themeTokens", "lightPalette", "darkPalette", "watchLayout", "buttonLabels", "agentBriefing", "phoneChrome":
                newValue = try validated(rawValue, as: key, at: field)
            case "phoneHomeModules", "navigationTabs", "quickActionButtons", "customCards", "items":
                guard let array = rawValue as? [Any] else { throw Problem.invalidJSON("\(field) 应为数组 [ ]。") }
                newValue = try array.enumerated().map { index, item in
                    let entry: Any
                    if let kind = item as? String, key == "navigationTabs" || key == "phoneHomeModules" {
                        entry = ["kind": kind]
                    } else if let action = item as? String, key == "quickActionButtons" {
                        entry = ["action": action]
                    } else {
                        entry = item
                    }
                    return try validated(entry, as: key, at: "\(field)[\(index)]")
                }
            case "quickButtons", "primaryMetrics", "pageOrder", "toolbarActions", "quickSocialTitles", "hiddenElements":
                guard let array = rawValue as? [String] else { throw Problem.invalidJSON("\(field) 应为文字数组 [ ]。") }
                newValue = try array.enumerated().map { index, raw in
                    let at = "\(field)[\(index)]"
                    switch key {
                    case "quickButtons": return try choice(raw, WatchQuickButtonKind.self, at)
                    case "primaryMetrics": return try choice(raw, WatchMetricKind.self, at)
                    case "pageOrder": return try choice(raw, WatchPageKind.self, at)
                    case "toolbarActions": return try choice(raw, AgentAppActionKind.self, at)
                    default: return raw
                    }
                }
            case "theme": newValue = try choice(rawValue, AppThemePreset.self, field)
            case "cornerStyle": newValue = try choice(rawValue, CardCornerStyle.self, field)
            case "appearance": newValue = try choice(rawValue, AgentAppearanceMode.self, field)
            case "density": newValue = try choice(rawValue, AgentLayoutDensity.self, field)
            case "surfaceStyle": newValue = try choice(rawValue, AgentSurfaceStyle.self, field)
            case "typography": newValue = try choice(rawValue, AgentTypographyStyle.self, field)
            case "action": newValue = try choice(rawValue, AgentAppActionKind.self, field)
            case "shape": newValue = try choice(rawValue, PhoneHomeModuleShape.self, field)
            case "styleVariant": newValue = try choice(rawValue, ModuleStyle.self, field)
            case "template": newValue = try choice(rawValue, AgentCustomCardTemplate.self, field)
            case "kind" where group == "phoneHomeModules":
                newValue = try choice(rawValue, PhoneHomeModuleKind.self, field)
            case "kind", "defaultTab": newValue = try choice(rawValue, AppTabKind.self, field)
            case "cardCornerRadius", "shadowIntensity", "progressValue", "defaultActivePage", "columnSpan", "maxItems":
                if let text = rawValue as? String, let number = Double(text), number.isFinite {
                    newValue = number
                } else {
                    newValue = rawValue
                }
            case "enabled", "prominent", "showIdleTip", "compactMetrics", "done":
                if let text = rawValue as? String, let bool = Bool(text.lowercased()) {
                    newValue = bool
                } else {
                    newValue = rawValue
                }
            default:
                if key.hasSuffix("Hex") {
                    newValue = try color(rawValue, field)
                } else {
                    guard let text = rawValue as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw Problem.invalidJSON("\(field) 请填写文字，或删除该字段。")
                    }
                    newValue = text
                }
            }
            try insert(newValue, key: key, into: &output)
        }

        if group == "navigationTabs" || group == "phoneHomeModules", output["enabled"] == nil {
            output["enabled"] = true
        }
        if group == "quickActionButtons", output["prominent"] == nil, output["action"] as? String == "startWalk" {
            output["prominent"] = true
        }
        // 以下几类在旧解码器中会被 try? 忽略，提前从原始字段报告错误。
        switch group {
        case "phoneHomeModules": try check(output, PhoneHomeModuleConfig.self, path)
        case "navigationTabs": try check(output, AgentTabConfig.self, path)
        case "phoneChrome": try check(output, AgentPhoneChromeSpec.self, path)
        case "customCards": try check(output, AgentCustomCardSpec.self, path)
        default: break
        }
        return output
    }

    private enum ModuleStyle: String, CaseIterable {
        case standard, compact, minimal, hero
    }

    private static func choice<T>(_ value: Any, _ type: T.Type, _ path: String) throws -> String
        where T: RawRepresentable & CaseIterable, T.RawValue == String {
        let allowed = T.allCases.map(\.rawValue)
        let token = (value as? String)?.replacingOccurrences(of: "_", with: "").lowercased()
        guard let match = allowed.first(where: { $0.lowercased() == token }) else {
            throw Problem.invalidJSON("\(path) 仅支持 \(allowed.joined(separator: "、"))。")
        }
        return match
    }

    private static func color(_ value: Any, _ path: String) throws -> String {
        var hex = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if hex.first == "#" || hex.first == "＃" { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.utf8.count == 6, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw Problem.invalidJSON("\(path) 需要六位十六进制颜色，例如 #14735F。")
        }
        return "#\(hex.uppercased())"
    }

    private static func check<T: Decodable>(_ value: Object, _ type: T.Type, _ path: String) throws {
        do {
            _ = try DogWalkJSON.makeDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
        } catch let DecodingError.keyNotFound(key, _) {
            throw Problem.invalidJSON("\(path) 缺少 \(key.stringValue)，请补上该字段。")
        } catch {
            throw Problem.invalidJSON("请检查 \(path) 中字段的类型。")
        }
    }
}

private extension AgentUILayoutSpec {
    /// 只检查本次粘贴的内容，保留旧版本已经保存的样式和数据。
    mutating func preparePastedLayout(mergingOnto base: Self, changed: Set<String>,
                                      shortModules: Bool, shortTabs: Bool) throws {
        typealias Problem = AgentLayoutParseError
        let cards = customCards ?? []
        let cardIDs = Set(cards.map(\.id))
        if changed.contains("customCards") {
            guard cards.count <= 8, cards.allSatisfy({ $0.items.count <= 8 }) else {
                throw Problem.invalidJSON("customCards 最多 8 张卡片，每张最多 8 项。")
            }
            guard cards.count == cardIDs.count, cardIDs.allSatisfy({
                $0.count <= 40 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }) else {
                throw Problem.invalidJSON("customCards 的 id 必须唯一，首尾不要留空格，长度不超过 40 个字符。")
            }
        }
        if changed.contains("phoneHomeModules") {
            var included = Set<String>()
            for (index, module) in phoneHomeModules.enumerated() {
                let path = "\(shortModules ? "modules" : "phoneHomeModules")[\(index)]"
                guard included.insert(module.id).inserted else {
                    throw Problem.invalidJSON("\(path) 模块重复，请只保留一项。")
                }
                if module.kind == .customCard {
                    guard let id = module.customCardID, cardIDs.contains(id) else {
                        throw Problem.invalidJSON("\(path) 的 customCardID 必须对应已有卡片的 id。")
                    }
                } else if module.customCardID != nil {
                    throw Problem.invalidJSON("\(path) 仅 customCard 类型可以引用卡片。")
                }
                if let span = module.columnSpan, span != 1 && span != 2 {
                    throw Problem.invalidJSON("\(path) 列宽只能为 1（半宽）或 2（全宽）。")
                }
                if let limit = module.maxItems, !(1...100).contains(limit) {
                    throw Problem.invalidJSON("\(path) 的显示条数须为 1 到 100 的整数。")
                }
                if let hidden = module.hiddenElements?.first(where: { !module.kind.allowedHiddenElements.contains($0) }) {
                    throw Problem.invalidJSON("\(path) 不支持隐藏 \(hidden.prefix(60))，请对照该模块的字段列表。")
                }
            }
            if shortModules {
                // 简版指定可见项。未列出的模块保留在设置中，可重新开启，包含尚未挂载的新卡片。
                let cardModules = cards.map { PhoneHomeModuleConfig(kind: .customCard, customCardID: $0.id) }
                for var prior in base.phoneHomeModules + Self.defaultPhoneModules + cardModules
                    where included.insert(prior.id).inserted {
                    prior.enabled = prior.kind == .quickActions
                    if prior.enabled { phoneHomeModules.insert(prior, at: 0) }
                    else { phoneHomeModules.append(prior) }
                }
            }
        }
        if changed.contains("navigationTabs"), var tabs = navigationTabs {
            var included = Set(tabs.map(\.kind))
            guard included.count == tabs.count else { throw Problem.invalidJSON("底部标签页不能重复。") }
            if shortTabs {
                for var prior in base.effectiveNavigationTabs + Self.defaultTabs where included.insert(prior.kind).inserted {
                    prior.enabled = prior.kind == .walks || prior.kind == .settings
                    if prior.kind == .walks { tabs.insert(prior, at: 0) }
                    else { tabs.append(prior) }
                }
                navigationTabs = tabs
            }
        }
        if changed.contains("phoneChrome") {
            let actions = phoneChrome?.quickActionButtons ?? []
            let toolbar = phoneChrome?.toolbarActions ?? []
            guard actions.count <= 6, actions.count < 6 || actions.contains(where: { $0.action == .startWalk }) else {
                throw Problem.invalidJSON("首页快捷操作最多 6 个，需为 startWalk 留一个位置。")
            }
            guard Set(actions.map(\.id)).count == actions.count else {
                throw Problem.invalidJSON("首页快捷操作重复，请去掉重复项或指定不同的 id。")
            }
            guard toolbar.count <= 4, Set(toolbar).count == toolbar.count else {
                throw Problem.invalidJSON("顶部工具栏最多 4 个动作，且不能重复。")
            }
        }
    }
}

private extension PhoneHomeModuleKind {
    var allowedHiddenElements: Set<String> {
        switch self {
        case .greetingHeader: ["headline", "subtitle", "themeBadge"]
        case .weatherPawTip: ["detail"]
        case .todayProgressHero: ["ringGauge", "avatar", "ageBadge", "walkCount", "watchBadge", "pottyPills"]
        case .quickActions: ["startWalk", "pee", "poop"]
        case .recentWalks: ["walkerName", "photoIcon", "sourceBadge", "pottyCounts"]
        default: []
        }
    }
}
