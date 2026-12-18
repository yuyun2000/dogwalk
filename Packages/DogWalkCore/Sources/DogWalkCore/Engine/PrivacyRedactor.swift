import Foundation

public enum PrivacyRedactor {
    /// 计算实际生效的脱敏模式：若选择了 homeRadius 但尚未设置家坐标，fail-closed 安全降级为 placeNameOnly，绝不静默泄露原始坐标。
    public static func effectiveMode(for settings: AgentPrivacySettings) -> AgentPrivacyMode {
        switch settings.mode {
        case .homeRadius:
            guard let home = settings.homeCenter, home.isValid, settings.homeRadiusMeters > 0 else {
                return .placeNameOnly
            }
            return .homeRadius
        case .placeNameOnly:
            return .placeNameOnly
        case .exact:
            return .exact
        }
    }

    /// 按 walkID 生成确定性随机抖动半径（+0m ~ +60m），避免多次出门在同一圆周裁切暴露精确圆心。
    public static func jitteredHomeRadius(baseMeters: Double, walkID: UUID) -> Double {
        let bytes = walkID.uuid
        let seed = UInt32(bytes.0) ^ (UInt32(bytes.1) << 8) ^ (UInt32(bytes.2) << 16)
        let extra = Double(seed % 61)
        return max(50, baseMeters) + extra
    }

    /// 按用户设置的 Agent 隐私级别对单条遛狗记录做脱敏。
    public static func redact(
        walk: WalkRecordDTO,
        settings: AgentPrivacySettings
    ) -> WalkRecordDTO {
        var copy = walk
        // 精确位置授权只适用于地点和路线。健康数据、训练标识及照片仅留在原记录中。
        copy.stepCount = nil
        copy.estimatedDistance = nil
        copy.averageHeartRate = nil
        copy.hkWorkoutID = nil
        copy.photoAssetIDs = nil
        copy.inlinePhotosBase64 = nil

        if !settings.includePottyEvents {
            copy.events.removeAll { $0.type == .pee || $0.type == .poop }
        }
        if !settings.includeSocialization {
            copy.events.removeAll { $0.type == .social }
        }

        let resolvedMode = effectiveMode(for: settings)

        switch resolvedMode {
        case .exact:
            if !settings.includeRoutes {
                copy.points = []
                copy.dogPoints = nil
                copy.bounds = nil
            }
            return copy

        case .placeNameOnly:
            // 若起点在已知家半径内（或因未设家坐标 fail-closed 降级），同步脱敏具体门牌/小区名仅留城市
            if let home = settings.homeCenter, home.isValid {
                let nearHome = isWalkNearHome(walk, home: home, radiusMeters: max(settings.homeRadiusMeters, 200))
                if nearHome {
                    copy.placeName = "家附近"
                }
            } else if settings.mode == .homeRadius {
                // Fail-closed 降级：未设家坐标，保守抹去可能含小区/门牌的 placeName
                copy.placeName = nil
            }
            copy.points = []
            copy.dogPoints = nil
            copy.bounds = nil
            copy.events = copy.events.map { event in
                var e = event
                e.latitude = nil
                e.longitude = nil
                return e
            }
            return copy

        case .homeRadius:
            guard let home = settings.homeCenter, home.isValid, settings.homeRadiusMeters > 0 else {
                // 理论上已被 effectiveMode 拦截，此处双保险 fail-closed
                copy.points = []
                copy.dogPoints = nil
                copy.bounds = nil
                copy.placeName = nil
                copy.events = copy.events.map { var e = $0; e.latitude = nil; e.longitude = nil; return e }
                return copy
            }
            let effectiveRadius = jitteredHomeRadius(baseMeters: settings.homeRadiusMeters, walkID: walk.id)
            if isWalkNearHome(walk, home: home, radiusMeters: effectiveRadius) {
                copy.placeName = "家附近"
            }

            if settings.includeRoutes {
                copy.points = copy.points.filter { point in
                    let coord = GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
                    return GeoMath.distanceMeters(from: home, to: coord) > effectiveRadius
                }
                if let dogPts = copy.dogPoints {
                    copy.dogPoints = dogPts.filter { point in
                        let coord = GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
                        return GeoMath.distanceMeters(from: home, to: coord) > effectiveRadius
                    }
                }
                let combined = copy.points + (copy.dogPoints ?? [])
                copy.bounds = GeoMath.bounds(for: combined)
            } else {
                copy.points = []
                copy.dogPoints = nil
                copy.bounds = nil
            }
            copy.events = copy.events.map { event in
                var e = event
                if let lat = e.latitude, let lon = e.longitude {
                    let coord = GeoCoordinate(latitude: lat, longitude: lon)
                    if GeoMath.distanceMeters(from: home, to: coord) <= effectiveRadius {
                        e.latitude = nil
                        e.longitude = nil
                    }
                }
                return e
            }
            return copy
        }
    }

    /// Agent 旅行日记保留文字和关联记录，移除照片及相册中的本地标识。
    public static func redact(trip: TripDTO) -> TripDTO {
        var copy = trip
        copy.coverAssetID = nil
        for index in copy.entries.indices {
            // Open Format 要求该字段为数组，保留空数组以便现有读取器解码。
            copy.entries[index].photoAssetIDs = []
            copy.entries[index].inlinePhotosBase64 = nil
        }
        return copy
    }

    /// 对聚类后的常去地点进行隐私保护，避免围绕家散步后的环形轨迹质心重新落回住宅坐标。
    public static func redact(
        places: [PlaceCluster],
        settings: AgentPrivacySettings
    ) -> [PlaceCluster] {
        let resolvedMode = effectiveMode(for: settings)
        switch resolvedMode {
        case .exact:
            return places
        case .placeNameOnly:
            return places.map { cluster in
                var copy = cluster
                copy.centroid = nil
                return copy
            }
        case .homeRadius:
            guard let home = settings.homeCenter, home.isValid else {
                return places.map { var c = $0; c.centroid = nil; return c }
            }
            let guardRadius = max(settings.homeRadiusMeters, 200) * 1.5
            return places.map { cluster in
                var copy = cluster
                if let c = copy.centroid,
                   GeoMath.distanceMeters(from: home, to: c) <= guardRadius {
                    copy.title = "家附近"
                    copy.centroid = nil
                }
                return copy
            }
        }
    }

    private static func isWalkNearHome(_ walk: WalkRecordDTO, home: GeoCoordinate, radiusMeters: Double) -> Bool {
        if let first = walk.points.first {
            let coord = GeoCoordinate(latitude: first.latitude, longitude: first.longitude)
            if GeoMath.distanceMeters(from: home, to: coord) <= radiusMeters {
                return true
            }
        }
        if let firstDog = walk.dogPoints?.first {
            let coord = GeoCoordinate(latitude: firstDog.latitude, longitude: firstDog.longitude)
            if GeoMath.distanceMeters(from: home, to: coord) <= radiusMeters {
                return true
            }
        }
        if let bounds = walk.bounds,
           GeoMath.distanceMeters(from: home, to: bounds.center) <= radiusMeters {
            return true
        }
        return false
    }

    public static func renderWalkMarkdown(
        walk: WalkRecordDTO,
        dogNamesByID: [UUID: String],
        socialTitlesByID: [UUID: String] = [:]
    ) -> String {
        let dogsText = walk.dogIDs.compactMap { dogNamesByID[$0] }.joined(separator: "、")
        let title = walk.placeName ?? walk.cityName ?? "遛狗记录"
        let dateStr = ChineseFormat.dateTime(walk.startDate)
        let durationStr = ChineseFormat.duration(TimeInterval(walk.activeSeconds))
        let distStr = ChineseFormat.distance(walk.distanceMeters)

        var lines: [String] = [
            "# \(title)（\(dateStr)）",
            "",
            "- **记录 ID**：`\(walk.id.uuidString)`",
            "- **狗狗**：\(dogsText.isEmpty ? "未指定" : dogsText)",
            "- **遛狗人**：\(walk.walkerName)",
            "- **来源**：\(walk.source.displayName)",
            "- **时长**：\(durationStr)",
            "- **距离**：\(distStr)"
        ]
        if let city = walk.cityName, !city.isEmpty {
            lines.append("- **城市**：\(city)")
        }
        if let note = walk.note, !note.isEmpty {
            lines.append("")
            lines.append("## 备注")
            lines.append(note)
        }
        if !walk.events.isEmpty {
            lines.append("")
            lines.append("## 过程事件（共 \(walk.events.count) 条）")
            for event in walk.events.sorted(by: { $0.timestamp < $1.timestamp }) {
                let t = ChineseFormat.timeOnly(event.timestamp)
                var desc = "- \(t) **\(event.type.displayName)**"
                if let score = event.stoolScore, let info = StoolScoreInfo.info(for: score) {
                    desc += "（\(info.label)）"
                }
                if let itemID = event.socialItemID, let title = socialTitlesByID[itemID] {
                    desc += "：\(title)"
                }
                if let reaction = event.reaction {
                    desc += " [\(reaction.displayName)]"
                }
                if let note = event.note, !note.isEmpty {
                    desc += " — \(note)"
                }
                lines.append(desc)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func renderTripMarkdown(trip: TripDTO) -> String {
        var lines: [String] = [
            "# \(trip.title)",
            "",
            "- **旅行 ID**：`\(trip.id.uuidString)`",
            "- **日期**：\(ChineseFormat.fullDate(trip.startDate)) – \(ChineseFormat.fullDate(trip.endDate))",
            "- **关联遛狗次数**：\(trip.walkIDs.count) 次"
        ]
        if let city = trip.city, !city.isEmpty {
            lines.append("- **目的地城市**：\(city)")
        }
        if let note = trip.note, !note.isEmpty {
            lines.append("")
            lines.append("## 简介")
            lines.append(note)
        }
        if !trip.entries.isEmpty {
            lines.append("")
            lines.append("## 每日旅行日记（共 \(trip.entries.count) 条）")
            for entry in trip.entries.sorted(by: { $0.day < $1.day }) {
                lines.append("")
                lines.append("### \(ChineseFormat.fullDate(entry.day))")
                if !entry.text.isEmpty {
                    lines.append(entry.text)
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func renderLLMsGuide() -> String {
        """
        # 带狗去（DogWalk）Agent 数据目录说明

        本目录由 iOS App「带狗去（DogWalk）」按 Open Format v\(DogWalkSchema.version) 原子增量写出。
        数据完全保存在用户本机或用户授权的文件目录中。**Agent 仅可读取以下文件，不得直接改写主数据文件；如需提出记录建议，仅可往 `inbox/` 目录写入 JSON 草案等待用户在 App 内确认。**

        ## 目录结构
        - `manifest.json`：格式版本、导出时间、隐私脱敏级别（含 `effectivePrivacyMode`）与开放的数据类别。
        - `index.json`：全部遛狗记录的轻量索引（建议先读此文件再按需加载具体记录）。
        - `dogs.json`：狗狗档案与能量等级/生日。
        - `places.json`：常去地点聚类统计（家附近与仅地点名模式下自动隐去坐标）。
        - `stats/daily.json`：按自然日聚合的遛狗次数、时长、距离与排泄次数。
        - `walks/YYYY/MM/<walkID>.json`：单次遛狗完整结构化记录（元数据、事件、脱敏后轨迹点）。
        - `walks/YYYY/MM/<walkID>.md`：单次遛狗的自然语言 Markdown 摘要，适合直接送入大模型上下文。
        - `walks/YYYY/MM/<walkID>.gpx`：标准 GPX 1.1 轨迹（仅在开启轨迹导出且非“仅地点名”模式时生成）。
        - `trips/<tripID>.json` 与 `trips/<tripID>.md`：狗狗旅行日记。
        - `weights.json`：体重历史记录。
        - `socialization.json`：社会化清单与正向接触进度（按时间倒序）。
        - `ui_layout.json`：当前 iPhone + Apple Watch 完整声明式界面设计规范（v2.0 全权限设计 DSL，见下文）。
        - `inbox/<proposalID>.json`：Agent 写入提议目录（支持记录草案与 `kind = "uiLayout"` 完整界面重构草案；按用户在 App 内设置的权限等级，可设为审批生效或自动实时托管生效）。

        ## Agent 界面最高设计权限（`ui_layout.json` / `propose_ui_layout`）
        作为用户的个人 Agent，你可通过 `dogwalk-mcp` 的 `get_ui_layout` 获取完整能力 Schema，并用 `propose_ui_layout` 深度定制整个 App 的视觉与结构（纯数据 JSON，零执行代码，安全可回滚）：
        1. **完整视觉 Design Tokens（`themeTokens`）**：自定义主题名、浅/深色外观（`system`/`light`/`dark`）、卡片材质（`warmPaper`/`liquidGlass`/`softElevated`/`outlinedMinimal`/`tintedGradient`）、字体气质（`rounded`/`editorialSerif`/`modernSans`/`technicalMono`）、排版密度（`compact`/`comfortable`/`spacious`）、精确圆角（8–32pt）、阴影强度（0–1.5），以及浅色/深色两套完整 10 色板（`canvasHex`、`canvasGradientEndHex`、`cardHex`、`innerChipHex`、`cardBorderHex`、`accentHex`、`secondaryAccentHex`、`primaryTextHex`、`secondaryTextHex`、`onAccentHex`）。
        2. **底部 Tab 导航编排（`navigationTabs` & `defaultTab`）**：自由排列/隐藏 Tab（`settings` 始终保留防锁死）、自定义每个 Tab 的标题与 SF Symbol 图标、指定默认启动 Tab。
        3. **首页元素、子元素与双列栅格（`phoneHomeModules`、`phoneChrome`、`customCards`）**：
           - 自定义首页标题、顶部工具栏按钮（`toolbarActions`）、快捷动作区按钮（`quickActionButtons`，支持自定义文案/图标/配色/主次样式）。
           - 决定全部 10 种内置模块 + 最多 8 张 Agent 原创 `customCards`（支持 `note`/`metrics`/`checklist`/`progress`/`actionLauncher` 5 种模板）的出现与顺序；相邻两个 `columnSpan: 1` 的模块自动组成**双列并排网格**！
           - 支持用 `hiddenElements` 精细隐藏内置卡片中的子元素（如 `ringGauge`、`pottyPills`、`themeBadge`、`watchBadge`、`sourceBadge` 等）及 `maxItems` 控制时间线条数。
        4. **Apple Watch 全权限编排（`watchLayout`）**：自定义手表主题主色/背景色、3 个页面（`controls`/`quickLog`/`status`）顺序与默认停靠页、按钮顺序与自定义文案、主屏指标与待机大标题/贴士。

        ## 重要口径说明
        - 轨迹与时长测得的是人的步行数据，不是狗自由奔跑的实际里程，汇报时请表述为「遛狗时长/路线」。
        - 若 `manifest.json` 显示 `effectivePrivacyMode` 为 `homeRadius` 或 `placeNameOnly`，家附近轨迹、坐标与门牌已自动隐藏或降级保护，缺失起终点属正常行为。
        """
    }
}
