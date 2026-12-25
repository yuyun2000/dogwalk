import Foundation

// MARK: - 1. 气象与地面防烫爪 / 防冻爪建议引擎（适配 Apple WeatherKit 实时天气）

public enum WalkWeatherCondition: String, Codable, Hashable, Sendable {
    case clear
    case mostlyClear
    case partlyCloudy
    case cloudy
    case fog
    case rain
    case heavyRain
    case thunderstorm
    case snow
    case freezing

    public static func fromWMOCode(_ code: Int) -> WalkWeatherCondition {
        switch code {
        case 0: return .clear
        case 1: return .mostlyClear
        case 2: return .partlyCloudy
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51...65, 80...82: return .rain
        case 66, 67: return .freezing
        case 71...77, 85, 86: return .snow
        case 95...99: return .thunderstorm
        default: return .cloudy
        }
    }
}

public enum PawHeatRiskLevel: String, Codable, Sendable {
    case freezingSnow
    case cool
    case comfortable
    case warmCaution
    case hotDanger
    case rainy

    public var badgeTitle: String {
        switch self {
        case .freezingSnow: "低温防冻爪"
        case .cool: "微凉舒适"
        case .comfortable: "适宜出门"
        case .warmCaution: "偏热注意补水"
        case .hotDanger: "高温防烫爪"
        case .rainy: "有雨备毛巾"
        }
    }

    public var systemImage: String {
        switch self {
        case .freezingSnow: "snowflake"
        case .cool: "wind"
        case .comfortable: "sun.max.fill"
        case .warmCaution: "thermometer.medium"
        case .hotDanger: "flame.fill"
        case .rainy: "cloud.rain.fill"
        }
    }
}

public struct WalkWeatherSnapshot: Codable, Hashable, Sendable {
    public var temperatureC: Double
    public var apparentTemperatureC: Double
    public var relativeHumidity: Int
    public var condition: WalkWeatherCondition
    /// 保留 WMO 码以兼容历史快照与测试
    public var weatherCode: Int
    public var isDaylight: Bool
    public var uvIndex: Int?
    public var conditionDescription: String?
    public var symbolName: String?
    public var fetchedAt: Date
    public var locationLabel: String?

    public init(
        temperatureC: Double,
        apparentTemperatureC: Double,
        relativeHumidity: Int,
        condition: WalkWeatherCondition? = nil,
        weatherCode: Int = 0,
        isDaylight: Bool,
        uvIndex: Int? = nil,
        conditionDescription: String? = nil,
        symbolName: String? = nil,
        fetchedAt: Date = .now,
        locationLabel: String? = nil
    ) {
        self.temperatureC = temperatureC
        self.apparentTemperatureC = apparentTemperatureC
        self.relativeHumidity = relativeHumidity
        self.condition = condition ?? WalkWeatherCondition.fromWMOCode(weatherCode)
        self.weatherCode = weatherCode
        self.isDaylight = isDaylight
        self.uvIndex = uvIndex
        self.conditionDescription = conditionDescription
        self.symbolName = symbolName
        self.fetchedAt = fetchedAt
        self.locationLabel = locationLabel
    }
}

public struct PawHeatAdvice: Equatable, Sendable {
    public let level: PawHeatRiskLevel
    /// 基于气温、晴阴日照与紫外线的柏油路面经验估算（明确标注为参考值，夜间不报地温烫爪）。
    public let estimatedAsphaltC: Int?
    public let headline: String
    public let detail: String
}

public enum PawHeatAdvisor {
    public static func isRainy(_ condition: WalkWeatherCondition) -> Bool {
        condition == .rain || condition == .heavyRain || condition == .thunderstorm
    }

    public static func isSnowOrFreezing(_ condition: WalkWeatherCondition) -> Bool {
        condition == .snow || condition == .freezing
    }

    public static func evaluate(_ snapshot: WalkWeatherSnapshot) -> PawHeatAdvice {
        let temp = Int(snapshot.temperatureC.rounded())
        let apparent = Int(snapshot.apparentTemperatureC.rounded())

        // 1. 降雪、冻雨或严寒冰冻天气
        if isSnowOrFreezing(snapshot.condition) || snapshot.temperatureC <= 0 {
            return PawHeatAdvice(
                level: .freezingSnow,
                estimatedAsphaltC: nil,
                headline: "\(temp)°C · 低温或冰雪路面，注意防冻爪与融雪盐",
                detail: "缩短单次在外停留时间，避开撒过融雪剂的路面，回家及时用温水擦洗并吹干爪缝。"
            )
        }

        // 2. 降水或雷雨天气
        if isRainy(snapshot.condition) {
            let rainLabel = snapshot.condition == .thunderstorm ? "雷雨" : (snapshot.condition == .heavyRain ? "大雨" : "有雨")
            return PawHeatAdvice(
                level: .rainy,
                estimatedAsphaltC: nil,
                headline: "\(temp)°C · \(rainLabel)，出门备好擦脚毛巾",
                detail: snapshot.condition == .thunderstorm
                    ? "雷雨天气易引起狗狗应激，建议暂缓出门或缩短如厕后尽快返家。"
                    : "湿滑路面放慢脚步，回家及时吹干脚缝与肚皮，幼犬避免着凉。"
            )
        }

        // 3. 日间柏油路面烫爪估算（Berens/兽医经验：晴天直晒柏油路通常比气温高 24–27°C）
        if snapshot.isDaylight {
            var asphaltBoost: Double
            switch snapshot.condition {
            case .clear, .mostlyClear:
                asphaltBoost = (snapshot.uvIndex ?? 5) >= 7 ? 27 : 25
            case .partlyCloudy:
                asphaltBoost = 15
            case .cloudy, .fog:
                asphaltBoost = 7
            default:
                asphaltBoost = 6
            }
            let estimatedAsphalt = Int((snapshot.temperatureC + asphaltBoost).rounded())

            if snapshot.temperatureC >= 30 || (snapshot.temperatureC >= 24 && estimatedAsphalt >= 50) {
                return PawHeatAdvice(
                    level: .hotDanger,
                    estimatedAsphaltC: estimatedAsphalt,
                    headline: "\(temp)°C · 柏油路估算约 \(estimatedAsphalt)°C，注意防烫爪",
                    detail: "建议选树荫或草地、改在早晚凉爽时段出门并随身带水（地温为经验估算，出门前可用手背贴地 5 秒实测）。"
                )
            }

            if snapshot.temperatureC >= 26 || (snapshot.temperatureC >= 22 && estimatedAsphalt >= 43) {
                return PawHeatAdvice(
                    level: .warmCaution,
                    estimatedAsphaltC: estimatedAsphalt,
                    headline: "\(temp)°C · 偏暖（估算路面约 \(estimatedAsphalt)°C）",
                    detail: "优先走阴凉路与草坪，带好便携饮水，高能量犬兴奋玩耍后注意及时降速散热。"
                )
            }
        } else {
            // 4. 夜间无直射日照：按闷热/中暑风险提示，不误报“32°C 柏油路烫爪”
            if snapshot.temperatureC >= 30 || snapshot.apparentTemperatureC >= 33 {
                return PawHeatAdvice(
                    level: .warmCaution,
                    estimatedAsphaltC: nil,
                    headline: "\(temp)°C · 夜间闷热（体感 \(apparent)°C），注意防中暑补水",
                    detail: "虽无日晒烫爪风险，但高湿高温下狗狗散热慢，建议放慢节奏、随身带水并留意喘气频率。"
                )
            }
        }

        if snapshot.temperatureC < 10 {
            return PawHeatAdvice(
                level: .cool,
                estimatedAsphaltC: nil,
                headline: "\(temp)°C · 天气偏凉，适合轻快散步",
                detail: "幼犬及短毛犬毛量相对薄，风大时注意控制在外停留时间。"
            )
        }

        return PawHeatAdvice(
            level: .comfortable,
            estimatedAsphaltC: nil,
            headline: "\(temp)°C · 温度舒适，非常适合出门遛弯",
            detail: "体感 \(apparent)°C，湿度 \(snapshot.relativeHumidity)%，尽情享受散步时光。"
        )
    }
}

// MARK: - 2. 统计分析引擎（周 / 月 / 按狗统计 + 无压力累计里程碑）

public enum StatsPeriod: String, CaseIterable, Sendable, Identifiable {
    case week = "近 7 天"
    case month = "近 30 天"
    case all = "全部累计"

    public var id: String { rawValue }
}

public struct DailyWalkBucket: Identifiable, Hashable, Sendable {
    public var id: String { dayKey }
    public let dayKey: String
    public let date: Date
    public let walkCount: Int
    public let activeMinutes: Int
    public let distanceMeters: Double
    public let peeCount: Int
    public let poopCount: Int
}

public struct StoolScoreDistribution: Identifiable, Hashable, Sendable {
    public var id: Int { score }
    public let score: Int
    public let label: String
    public let count: Int
}

public struct CollarTotals: Sendable {
    public private(set) var sessions = 0, partial = 0, steps = 0, measuredSteps = 0
    public private(set) var rest = 0, walk = 0, run = 0, sprint = 0, shake = 0
    public private(set) var bursts = 0, intense = 0, measuredIntensity = 0
    public private(set) var meters = 0.0, topSpeed = 0.0
    public private(set) var estimated = 0, missingSeconds = 0
    public var recorded: Int { rest + walk + run + sprint + shake }

    init(_ walks: [WalkRecordDTO], dogID: UUID?) {
        var seen = Set<UUID>()
        for w in walks where seen.insert(w.id).inserted {
            guard let m = w.dogActivity else {
                if w.dogDistanceMeters != nil || w.collarSessionID != nil || w.source == .collar { partial += 1 }
                continue
            }
            if let dogID, (m.wearerID ?? (w.dogIDs.count == 1 ? w.dogIDs.first : nil)) != dogID { continue }
            sessions += 1
            meters += max(0, m.fusedDistanceMeters)
            if let value = m.estimatedSteps { steps += max(0, value); measuredSteps += 1 }
            if let value = m.highIntensitySeconds { intense += max(0, value); measuredIntensity += 1 }
            if m.includesStepDistance == true { estimated += 1 }
            rest += max(0, m.restSeconds)
            walk += max(0, m.walkSeconds)
            run += max(0, m.trotSeconds)
            sprint += max(0, m.sprintSeconds)
            shake += max(0, m.shakeSeconds ?? 0)
            bursts += max(0, m.sprintCount)
            topSpeed = max(topSpeed, m.maxSpeedKmh)
            missingSeconds += m.gaitSamples?.filter { $0 == 255 }.count ?? 0
        }
    }
}

public struct WalkAnalyticsReport: Sendable {
    public let collar: CollarTotals
    public let period: StatsPeriod
    public let totalWalks: Int
    public let activeDaysCount: Int
    public let totalActiveSeconds: Int
    public let totalDistanceMeters: Double
    public let longestWalkMeters: Double
    public let totalPees: Int
    public let totalPoops: Int
    public let averageWalkMinutes: Int
    public let dailyBuckets: [DailyWalkBucket]
    public let stoolDistribution: [StoolScoreDistribution]
}

public enum WalkAnalyticsEngine {
    public static func buildReport(
        walks: [WalkRecordDTO],
        events: [WalkEventDTO],
        dogID: UUID?,
        period: StatsPeriod,
        referenceDate: Date = .now,
        includeUnassignedWhenFilteringDog: Bool = false
    ) -> WalkAnalyticsReport {
        let cal = ChineseFormat.calendar
        let startOfToday = cal.startOfDay(for: referenceDate)
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? referenceDate.addingTimeInterval(86400)

        let cutoff: Date?
        let bucketDays: Int
        switch period {
        case .week:
            cutoff = cal.date(byAdding: .day, value: -6, to: startOfToday)
            bucketDays = 7
        case .month:
            cutoff = cal.date(byAdding: .day, value: -29, to: startOfToday)
            bucketDays = 30
        case .all:
            cutoff = nil
            bucketDays = 14
        }

        let scope = DogRecordScope(dogID)
        let filteredWalks = walks.filter { w in
            let dogOK = scope.includes(walkDogIDs: w.dogIDs) || (includeUnassignedWhenFilteringDog && w.dogIDs.isEmpty)
            let dateOK = (cutoff == nil || w.startDate >= cutoff!) && w.startDate < endOfToday
            return dogOK && dateOK
        }

        let filteredEvents = events.filter { e in
            let dogOK = scope.includes(eventDogID: e.dogID) || (includeUnassignedWhenFilteringDog && e.dogID == nil)
            let dateOK = (cutoff == nil || e.timestamp >= cutoff!) && e.timestamp < endOfToday
            return dogOK && dateOK
        }

        let totalSec = filteredWalks.reduce(0) { $0 + $1.activeSeconds }
        let ownerWalks = filteredWalks.filter { $0.source != .collar }
        let totalDist = ownerWalks.reduce(0.0) { $0 + $1.distanceMeters }
        let longest = ownerWalks.map(\.distanceMeters).max() ?? 0
        let activeDays = Set(filteredWalks.map { ChineseFormat.dayKey($0.startDate) }).count
        let totalPees = filteredEvents.filter { $0.type == .pee }.count
        let poops = filteredEvents.filter { $0.type == .poop }

        // 按天生成连续柱状图桶
        var walksByDay: [String: [WalkRecordDTO]] = [:]
        for w in filteredWalks {
            walksByDay[ChineseFormat.dayKey(w.startDate), default: []].append(w)
        }
        var eventsByDay: [String: [WalkEventDTO]] = [:]
        for e in filteredEvents {
            eventsByDay[ChineseFormat.dayKey(e.timestamp), default: []].append(e)
        }

        var buckets: [DailyWalkBucket] = []
        for offset in stride(from: bucketDays - 1, through: 0, by: -1) {
            guard let day = cal.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
            let key = ChineseFormat.dayKey(day)
            let dayWalks = walksByDay[key] ?? []
            let dayEvents = eventsByDay[key] ?? []
            buckets.append(DailyWalkBucket(
                dayKey: key,
                date: day,
                walkCount: dayWalks.count,
                activeMinutes: dayWalks.reduce(0) { $0 + $1.activeSeconds } / 60,
                distanceMeters: dayWalks.filter { $0.source != .collar }.reduce(0.0) { $0 + $1.distanceMeters },
                peeCount: dayEvents.filter { $0.type == .pee }.count,
                poopCount: dayEvents.filter { $0.type == .poop }.count
            ))
        }

        // 1-7 便便性状统计
        var scoreCounts: [Int: Int] = [:]
        for p in poops {
            if let s = p.stoolScore {
                scoreCounts[s, default: 0] += 1
            }
        }
        let stoolDist = StoolScoreInfo.all.compactMap { info -> StoolScoreDistribution? in
            let c = scoreCounts[info.score] ?? 0
            return c > 0 ? StoolScoreDistribution(score: info.score, label: info.label, count: c) : nil
        }

        let avgMin = filteredWalks.isEmpty ? 0 : (totalSec / filteredWalks.count) / 60

        return WalkAnalyticsReport(
            collar: CollarTotals(filteredWalks, dogID: dogID),
            period: period,
            totalWalks: filteredWalks.count,
            activeDaysCount: activeDays,
            totalActiveSeconds: totalSec,
            totalDistanceMeters: totalDist,
            longestWalkMeters: longest,
            totalPees: totalPees,
            totalPoops: poops.count,
            averageWalkMinutes: avgMin,
            dailyBuckets: buckets,
            stoolDistribution: stoolDist
        )
    }
}

// MARK: - 3. 忘关遛狗检测引擎（到家停留 / 长时间静止兜底）

public enum AutoEndDetectionReason: Equatable, Sendable {
    case returnedHome(stayedMinutes: Int)
    case stationaryTooLong(minutes: Int)

    public var message: String {
        switch self {
        case .returnedHome(let m):
            "检测到你已回到家附近停留约 \(m) 分钟，是否忘记结束本次遛狗？"
        case .stationaryTooLong(let m):
            "已连续约 \(m) 分钟几乎没有移动，要结束并保存本次遛狗吗？"
        }
    }
}

public enum AutoEndDetector {
    /// 纯函数判定：统一使用与 `RoutePoint.timestampOffsetSeconds` 同基准的 `wallClockElapsedSeconds`（挂钟偏移，含暂停），
    /// 并以 `activeElapsedSeconds` 校验最短散步时长，避免暂停后时间基错位与室内小幅漂移重置静止计时。
    public static func evaluate(
        points: [RoutePoint],
        wallClockElapsedSeconds: Double,
        activeElapsedSeconds: Int? = nil,
        homeCenter: GeoCoordinate?,
        homeRadiusMeters: Double = 120,
        minWalkSecondsBeforeCheck: Int = 300,
        homeStayThresholdSeconds: Double = 480,
        stationaryThresholdSeconds: Double = 600,
        stationaryMaxDriftMeters: Double = 25
    ) -> AutoEndDetectionReason? {
        let effectiveActive = activeElapsedSeconds ?? Int(wallClockElapsedSeconds)
        guard effectiveActive >= minWalkSecondsBeforeCheck, let last = points.last else {
            return nil
        }

        // 1. 检查是否曾走出家门外，现在已重返家附近并持续停留满阈值
        if let homeCenter, homeCenter.isValid {
            let lastCoord = GeoCoordinate(latitude: last.latitude, longitude: last.longitude)
            let isCurrentlyHome = GeoMath.distanceMeters(from: homeCenter, to: lastCoord) <= homeRadiusMeters
            let everLeftHome = points.contains { pt in
                GeoMath.distanceMeters(from: homeCenter, to: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude)) > max(homeRadiusMeters * 1.5, 180)
            }
            if isCurrentlyHome && everLeftHome {
                // 找到最后一次位于家半径之外的索引，从其后的第一个“回到家半径内”的点开始计算实际到家停留时长
                if let lastOutsideIdx = points.lastIndex(where: { pt in
                    GeoMath.distanceMeters(from: homeCenter, to: GeoCoordinate(latitude: pt.latitude, longitude: pt.longitude)) > homeRadiusMeters
                }) {
                    let returnedHomeIdx = min(points.count - 1, lastOutsideIdx + 1)
                    let arrivedHomeAt = points[returnedHomeIdx].timestampOffsetSeconds
                    let stayed = wallClockElapsedSeconds - arrivedHomeAt
                    if stayed >= homeStayThresholdSeconds {
                        return .returnedHome(stayedMinutes: max(1, Int((stayed / 60).rounded())))
                    }
                }
            }
        }

        // 2. 长时间未产生实质位移：
        //    (a) 距最后一个点超过阈值；或 (b) 最近 stationaryThresholdSeconds 窗口内的全部点最大跨度 <= stationaryMaxDriftMeters（抵抗室内 GPS 漂移）
        let idleSinceLastPoint = wallClockElapsedSeconds - last.timestampOffsetSeconds
        if idleSinceLastPoint >= stationaryThresholdSeconds {
            return .stationaryTooLong(minutes: max(1, Int((idleSinceLastPoint / 60).rounded())))
        }

        let windowStart = wallClockElapsedSeconds - stationaryThresholdSeconds
        if windowStart >= 0, let firstPoint = points.first, firstPoint.timestampOffsetSeconds <= windowStart {
            let lastCoord = GeoCoordinate(latitude: last.latitude, longitude: last.longitude)
            let windowPoints = points.filter { $0.timestampOffsetSeconds >= windowStart }
            let maxDrift = windowPoints.map {
                GeoMath.distanceMeters(from: lastCoord, to: GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude))
            }.max() ?? 0
            if maxDrift <= stationaryMaxDriftMeters {
                return .stationaryTooLong(minutes: max(1, Int((stationaryThresholdSeconds / 60).rounded())))
            }
        }

        return nil
    }
}
