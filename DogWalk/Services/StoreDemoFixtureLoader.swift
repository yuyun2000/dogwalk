#if DEBUG
import CoreLocation
import DogWalkCore
import Foundation
import SwiftData
import UIKit

/// 商店展示素材与模拟器预览专用隔离数据夹具（仅在 DEBUG 且显式传入 `--store-demo-fixtures` 时生效）。
/// 全部数据运行在内存数据库与独立 UserDefaults 中，仅使用公开公园地标与虚构示例宠物，绝不触碰真实用户数据或网络。
@MainActor
enum StoreDemoFixtureLoader {
    private static var hasPopulated = false

    static var requestedTab: AppTabKind? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--demo-tab=") {
                let raw = String(arg.dropFirst("--demo-tab=".count))
                return AppTabKind(rawValue: raw)
            }
        }
        return nil
    }

    static var requestedScreen: String? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--demo-screen=") {
                return String(arg.dropFirst("--demo-screen=".count))
            }
        }
        return nil
    }

    static var requestedDog: String? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--demo-dog=") {
                return String(arg.dropFirst("--demo-dog=".count))
            }
        }
        return nil
    }

    static var requestedTheme: String? {
        for arg in ProcessInfo.processInfo.arguments {
            if arg.hasPrefix("--demo-theme=") {
                return String(arg.dropFirst("--demo-theme=".count))
            }
        }
        return nil
    }

    static func populateIfNeeded(
        context: ModelContext,
        settings: AppSettingsStore,
        weather: WeatherService
    ) {
        guard !hasPopulated else { return }
        hasPopulated = true

        let cal = ChineseFormat.calendar
        let now = Date()

        // 1. 遛狗人
        let walkers = (try? context.fetch(FetchDescriptor<WalkerEntity>())) ?? []
        let meWalker = walkers.first(where: \.isMe) ?? {
            let w = WalkerEntity(name: "我", isMe: true)
            context.insert(w)
            return w
        }()
        let familyWalker = WalkerEntity(name: "家人", isMe: false)
        context.insert(familyWalker)

        // 2. 示例狗狗（成犬柯基「米糕」+ 12周龄边牧幼犬「豆包」，展示成犬进度环 + 幼犬护膝/社会化黄金期）
        let migaoID = UUID(uuidString: "11111111-2222-3333-4444-555555550001") ?? UUID()
        let doubaoID = UUID(uuidString: "11111111-2222-3333-4444-555555550002") ?? UUID()

        let migaoBirthday = cal.date(byAdding: .month, value: -26, to: now)
        let doubaoBirthday = cal.date(byAdding: .day, value: -82, to: now) // ~11.7 周龄幼犬

        let migao = DogEntity(
            id: migaoID,
            name: "米糕",
            breed: "威尔士柯基",
            birthday: migaoBirthday,
            energyLevel: .medium,
            customDailyGoalMinutes: 60,
            avatarData: makeDogAvatarJPEG(
                bgHex: 0xFDE7C8,
                earHex: 0xD9822B,
                faceHex: 0xF5B971,
                accentHex: 0x5C3A21,
                isBorderCollie: false
            ),
            createdAt: cal.date(byAdding: .day, value: -200, to: now) ?? now
        )
        let doubao = DogEntity(
            id: doubaoID,
            name: "豆包",
            breed: "边境牧羊犬",
            birthday: doubaoBirthday,
            energyLevel: .high,
            avatarData: makeDogAvatarJPEG(
                bgHex: 0xDCEFE3,
                earHex: 0x262C33,
                faceHex: 0xFFFFFF,
                accentHex: 0x1F242A,
                isBorderCollie: true
            ),
            createdAt: cal.date(byAdding: .day, value: -30, to: now) ?? now
        )
        context.insert(migao)
        context.insert(doubao)

        // 默认选中「米糕」；若传入 `--demo-dog=puppy` 则选中幼犬「豆包」
        settings.selectedDogID = (requestedDog == "puppy") ? doubaoID : migaoID

        // 常住地使用公开公园地标（深圳人才公园附近，标准 WGS-84，绝不涉及真实私人地址）
        let homeWGS = GeoCoordinate(latitude: 22.5186, longitude: 113.9422)
        settings.setHome(coordinate: homeWGS, label: "深圳湾 · 人才公园东")
        settings.weatherTipEnabled = true
        settings.autoEndGuardEnabled = true
        settings.puppyCapAlertEnabled = true
        settings.unwalkedReminderEnabled = true
        settings.unwalkedReminderHour = 20
        settings.unwalkedReminderMinute = 30
        settings.poopOverdueReminderEnabled = true
        settings.poopOverdueHours = 14
        settings.hkWriteMode = .otherProtectVO2
        settings.showFullHome = true

        if requestedTheme == "layout" {
            // Exercise the same paste, merge and persistence path as the import sheet.
            if let sample = try? AgentLayoutJSONExtractor.parse(rawText: AppSettingsStore.layoutExample) {
                var layout = sample.layout
                if ProcessInfo.processInfo.arguments.contains("--demo-hide-tabs") {
                    layout.navigationTabs = AgentUILayoutSpec.defaultTabs.map {
                        AgentTabConfig(kind: $0.kind, enabled: $0.kind == .walks || $0.kind == .settings)
                    }
                }
                settings.applyAgentLayout(layout, designer: "示例")
            }
        } else if requestedTheme == "matcha" {
            let aiLayout = AgentUILayoutSpec(
                theme: .sunlitMeadow,
                customGreeting: "微风正好，去公园闻闻青草香吧",
                agentBriefing: AgentBriefingCardData(
                    title: "AI 遛狗简报",
                    message: "米糕本周已连续 6 天达标，建议傍晚去深圳湾沿线轻松散步 15 分钟即可闭合今日圆环。",
                    badge: "AI 定制",
                    updatedBy: "AI 界面设计师",
                    updatedAt: now
                ),
                updatedAt: now,
                designedBy: "AI 界面设计师",
                themeTokens: AgentThemeTokens(
                    customThemeName: "京都抹茶手账",
                    appearance: .light,
                    surfaceStyle: .warmPaper,
                    typography: .rounded,
                    density: .comfortable,
                    cardCornerRadius: 22,
                    lightPalette: AgentColorPaletteOverride(
                        canvasHex: "#F4F7F1",
                        canvasGradientEndHex: "#E8F0E2",
                        cardHex: "#FCFDFA",
                        innerChipHex: "#EBF2E4",
                        cardBorderHex: "#D2E0C8",
                        accentHex: "#3A7D56",
                        secondaryAccentHex: "#D9863B",
                        primaryTextHex: "#1E2F23",
                        secondaryTextHex: "#5B7062",
                        onAccentHex: "#FFFFFF"
                    )
                )
            )
            settings.applyAgentLayout(aiLayout, designer: "AI 界面设计师")
        }

        // 3. 预设清晰的 Apple 天气快照（避免未签名模拟器报 WeatherKit 错误）
        let demoWeather = WalkWeatherSnapshot(
            temperatureC: 20.6,
            apparentTemperatureC: 20.4,
            relativeHumidity: 56,
            condition: .partlyCloudy,
            weatherCode: 2,
            isDaylight: true,
            uvIndex: 2,
            conditionDescription: "多云微风",
            symbolName: "cloud.sun.fill",
            fetchedAt: now,
            locationLabel: "深圳湾"
        )
        weather.snapshot = demoWeather
        weather.advice = PawHeatAdvisor.evaluate(demoWeather)
        weather.attributionLegalURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")
        weather.lastError = nil

        // 4. 构造近 14 天丰富真实的深圳公开公园散步记录 + 惠州双月湾周末旅行
        let tripID = UUID(uuidString: "22222222-3333-4444-5555-666666660001") ?? UUID()
        var tripWalkIDs: [UUID] = []

        struct WalkSpec {
            let daysAgo: Int
            let hour: Int
            let minute: Int
            let durationMin: Int
            let distanceMeters: Double
            let heartRate: Double
            let source: WalkSource
            let walker: WalkerEntity
            let dogs: [UUID]
            let place: String
            let city: String
            let centerLat: Double
            let centerLon: Double
            let radiusMeters: Double
            let note: String?
            let peeCount: Int
            let poopScore: Int?
            let socialNote: String?
            let isTrip: Bool
        }

        let specs: [WalkSpec] = [
            // 今天（2次：上午人才公园 24m + 下午深圳湾公园 21m = 45/60m -> 75% 进度环）
            WalkSpec(daysAgo: 0, hour: 8, minute: 15, durationMin: 24, distanceMeters: 1680, heartRate: 102, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", centerLat: 22.5174, centerLon: 113.9410, radiusMeters: 165, note: "晨光特别温柔，绕湖走了一整圈，遇到两只柴犬玩得很开心。", peeCount: 2, poopScore: 2, socialNote: "遇到小型犬", isTrip: false),
            WalkSpec(daysAgo: 0, hour: 15, minute: 20, durationMin: 21, distanceMeters: 1450, heartRate: 106, source: .watch, walker: meWalker, dogs: [migaoID, doubaoID], place: "深圳湾公园", city: "深圳市", centerLat: 22.5138, centerLon: 113.9422, radiusMeters: 135, note: "绿道微风很舒服，豆包第一次看到海鸥好奇地坐着看了好久。", peeCount: 2, poopScore: 2, socialNote: "草坪野餐人群", isTrip: false),

            // 昨天
            WalkSpec(daysAgo: 1, hour: 7, minute: 50, durationMin: 28, distanceMeters: 1920, heartRate: 104, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", centerLat: 22.5170, centerLon: 113.9415, radiusMeters: 180, note: "状态很好，全程不爆冲。", peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 1, hour: 18, minute: 30, durationMin: 35, distanceMeters: 2480, heartRate: 108, source: .phone, walker: familyWalker, dogs: [migaoID], place: "香蜜公园", city: "深圳市", centerLat: 22.5488, centerLon: 114.0112, radiusMeters: 210, note: "家人帮忙带去玫瑰园栈道散步。", peeCount: 3, poopScore: 2, socialNote: "慢跑路人", isTrip: false),
            WalkSpec(daysAgo: 1, hour: 17, minute: 10, durationMin: 10, distanceMeters: 620, heartRate: 96, source: .watch, walker: meWalker, dogs: [doubaoID], place: "深圳人才公园", city: "深圳市", centerLat: 22.5180, centerLon: 113.9418, radiusMeters: 110, note: "幼犬护膝短训，10 分钟准时结束。", peeCount: 1, poopScore: 2, socialNote: "婴儿车经过", isTrip: false),

            // 2 天前
            WalkSpec(daysAgo: 2, hour: 8, minute: 20, durationMin: 31, distanceMeters: 2150, heartRate: 105, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳湾公园", city: "深圳市", centerLat: 22.5142, centerLon: 113.9416, radiusMeters: 145, note: "沿绿道慢慢嗅闻探索。", peeCount: 2, poopScore: 3, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 2, hour: 19, minute: 10, durationMin: 30, distanceMeters: 2040, heartRate: 101, source: .watch, walker: meWalker, dogs: [migaoID], place: "前海石公园", city: "深圳市", centerLat: 22.5262, centerLon: 113.8935, radiusMeters: 190, note: "看摩天轮日落，大草坪很宽敞。", peeCount: 2, poopScore: 2, socialNote: "滑板少年", isTrip: false),

            // 3 天前
            WalkSpec(daysAgo: 3, hour: 8, minute: 10, durationMin: 26, distanceMeters: 1780, heartRate: 99, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", centerLat: 22.5176, centerLon: 113.9408, radiusMeters: 165, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 3, hour: 18, minute: 45, durationMin: 38, distanceMeters: 2620, heartRate: 110, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳湾公园", city: "深圳市", centerLat: 22.5132, centerLon: 113.9412, radiusMeters: 150, note: "傍晚微风超舒服。", peeCount: 3, poopScore: 2, socialNote: nil, isTrip: false),

            // 4 天前
            WalkSpec(daysAgo: 4, hour: 8, minute: 30, durationMin: 29, distanceMeters: 1980, heartRate: 103, source: .watch, walker: meWalker, dogs: [migaoID], place: "莲花山公园", city: "深圳市", centerLat: 22.5536, centerLon: 114.0585, radiusMeters: 210, note: "风筝广场边缘阴凉小路。", peeCount: 2, poopScore: 3, socialNote: "放风筝人群", isTrip: false),
            WalkSpec(daysAgo: 4, hour: 19, minute: 0, durationMin: 27, distanceMeters: 1820, heartRate: 100, source: .phone, walker: familyWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", centerLat: 22.5168, centerLon: 113.9414, radiusMeters: 160, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),

            // 5 天前（双月湾周末旅行 Day 2）
            WalkSpec(daysAgo: 5, hour: 9, minute: 10, durationMin: 46, distanceMeters: 3180, heartRate: 112, source: .watch, walker: meWalker, dogs: [migaoID], place: "双月湾海滨栈道", city: "惠州市", centerLat: 22.5928, centerLon: 114.8892, radiusMeters: 280, note: "清晨沙滩几乎没人，米糕踩着浅浪跑得耳朵都在飞！", peeCount: 3, poopScore: 2, socialNote: "海浪声", isTrip: true),

            // 6 天前（双月湾周末旅行 Day 1）
            WalkSpec(daysAgo: 6, hour: 16, minute: 40, durationMin: 42, distanceMeters: 2860, heartRate: 109, source: .watch, walker: meWalker, dogs: [migaoID], place: "双月湾观景海岸", city: "惠州市", centerLat: 22.5912, centerLon: 114.8865, radiusMeters: 260, note: "第一次带米糕自驾看海，抵达民宿放下行李就冲去吹海风。", peeCount: 3, poopScore: 2, socialNote: "自驾长途乘车", isTrip: true),

            // 8 天前
            WalkSpec(daysAgo: 8, hour: 18, minute: 20, durationMin: 34, distanceMeters: 2340, heartRate: 105, source: .watch, walker: meWalker, dogs: [migaoID], place: "香蜜公园", city: "深圳市", centerLat: 22.5492, centerLon: 114.0108, radiusMeters: 210, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false)
        ]

        for spec in specs {
            guard let baseDay = cal.date(byAdding: .day, value: -spec.daysAgo, to: now) else { continue }
            var comps = cal.dateComponents([.year, .month, .day], from: baseDay)
            comps.hour = spec.hour
            comps.minute = spec.minute
            let start = cal.date(from: comps) ?? baseDay
            let end = start.addingTimeInterval(TimeInterval(spec.durationMin * 60))

            let points = makeScenicLoopTrack(
                centerLat: spec.centerLat,
                centerLon: spec.centerLon,
                radiusMeters: spec.radiusMeters,
                startDate: start,
                durationSeconds: TimeInterval(spec.durationMin * 60),
                count: 42
            )

            let walkID = UUID()
            if spec.isTrip {
                tripWalkIDs.append(walkID)
            }

            let walk = WalkEntity(
                id: walkID,
                startDate: start,
                endDate: end,
                activeSeconds: spec.durationMin * 60,
                distanceMeters: spec.distanceMeters,
                averageHeartRate: nil,
                source: spec.source,
                walkerID: spec.walker.id,
                walkerName: spec.walker.name,
                dogIDs: spec.dogs,
                tripID: spec.isTrip ? tripID : nil,
                placeName: spec.place,
                cityName: spec.city,
                note: spec.note,
                points: points,
                updatedAt: end
            )
            context.insert(walk)
            LocalHealthBoundary.upsertLink(walkID: walkID, averageHeartRate: spec.heartRate, in: context)

            let primaryDog = spec.dogs.first ?? migaoID
            for i in 0..<spec.peeCount {
                let pt = points[min(points.count - 1, 6 + i * 11)]
                context.insert(WalkEventEntity(
                    walkID: walkID,
                    type: .pee,
                    timestamp: start.addingTimeInterval(pt.timestampOffsetSeconds),
                    latitude: pt.latitude,
                    longitude: pt.longitude,
                    dogID: primaryDog
                ))
            }
            if let score = spec.poopScore {
                let pt = points[points.count / 2]
                context.insert(WalkEventEntity(
                    walkID: walkID,
                    type: .poop,
                    timestamp: start.addingTimeInterval(pt.timestampOffsetSeconds),
                    latitude: pt.latitude,
                    longitude: pt.longitude,
                    stoolScore: score,
                    dogID: primaryDog,
                    note: score == 4 ? "成型健康" : nil
                ))
            }
            if let social = spec.socialNote {
                let pt = points[min(points.count - 1, (points.count * 3) / 4)]
                context.insert(WalkEventEntity(
                    walkID: walkID,
                    type: .social,
                    timestamp: start.addingTimeInterval(pt.timestampOffsetSeconds),
                    latitude: pt.latitude,
                    longitude: pt.longitude,
                    dogID: spec.dogs.last ?? primaryDog,
                    reaction: .curious,
                    note: social
                ))
            }
        }

        // 5. 旅行日记（双月湾看海周末）
        if let tripStart = cal.date(byAdding: .day, value: -6, to: now),
           let tripEnd = cal.date(byAdding: .day, value: -5, to: now) {
            let trip = TripEntity(
                id: tripID,
                title: "惠州双月湾 · 看海周末",
                startDate: tripStart,
                endDate: tripEnd,
                city: "惠州市",
                note: "带米糕第一次去海边过周末，人少沙软，两天走了 6 公里海景线。",
                walkIDs: tripWalkIDs,
                updatedAt: tripEnd
            )
            context.insert(trip)
            context.insert(TripEntryEntity(
                tripID: tripID,
                day: tripStart,
                text: "下午四点半抵达双月湾，米糕一开始对着浪花汪汪叫，五分钟后就爱上在湿沙滩里撒欢啦。"
            ))
            context.insert(TripEntryEntity(
                tripID: tripID,
                day: tripEnd,
                text: "清晨九点趁涨潮前走完海滨栈道，吹干毛发吃饱狗粮，回程在后座睡了一整路。"
            ))
        }

        // 6. 体重成长曲线（米糕稳定成犬曲线 + 豆包幼犬快速成长期曲线）
        let migaoWeights: [(Int, Double)] = [
            (90, 11.8), (75, 11.7), (60, 11.6), (45, 11.5), (30, 11.4), (15, 11.3), (3, 11.2)
        ]
        for (daysAgo, kg) in migaoWeights {
            let d = cal.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            context.insert(WeightEntryEntity(dogID: migaoID, date: d, kg: kg, note: daysAgo == 3 ? "体型标准" : nil))
        }
        let doubaoWeights: [(Int, Double)] = [
            (28, 3.2), (21, 3.8), (14, 4.5), (7, 5.1), (1, 5.7)
        ]
        for (daysAgo, kg) in doubaoWeights {
            let d = cal.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            context.insert(WeightEntryEntity(dogID: doubaoID, date: d, kg: kg, note: daysAgo == 1 ? "食欲超好" : nil))
        }

        // 7. 社会化清单体验（为豆包和米糕打勾 18 项，呈现饱满进度）
        let items = ((try? context.fetch(FetchDescriptor<SocialItemEntity>())) ?? []).sorted { $0.sortOrder < $1.sortOrder }
        let reactions: [SocialReaction] = [.calm, .curious, .curious, .calm, .calm]
        for (idx, item) in items.prefix(18).enumerated() {
            let day = cal.date(byAdding: .day, value: -(idx % 12), to: now) ?? now
            context.insert(SocialExposureEntity(
                dogID: doubaoID,
                itemID: item.id,
                date: day,
                reaction: reactions[idx % reactions.count],
                note: idx < 3 ? "状态自然，给小零食奖励" : nil
            ))
            context.insert(SocialExposureEntity(
                dogID: migaoID,
                itemID: item.id,
                date: day,
                reaction: .calm
            ))
        }

        _ = PersistenceHelper.save(context, source: "StoreDemoFixtureLoader")

        // 8. 若指定 `--demo-screen=activeWalk`，注入进行中的深圳湾海岸实况遛狗
        if requestedScreen == "activeWalk" {
            populateLiveActiveWalkDemo(dogID: migaoID, dogName: "米糕", now: now)
        }
    }

    private static func populateLiveActiveWalkDemo(dogID: UUID, dogName: String, now: Date) {
        let session = WalkSessionManager.shared
        let start = now.addingTimeInterval(-18 * 60 - 42)
        let points = makeScenicLoopTrack(
            centerLat: 22.5174,
            centerLon: 113.9410,
            radiusMeters: 175,
            startDate: start,
            durationSeconds: 1122,
            count: 34,
            arcFraction: 0.72
        )
        let walkID = UUID()
        session.isRecording = true
        session.isPaused = false
        session.activeWalkID = walkID
        session.activeStartDate = start
        session.activeElapsedSeconds = 1122
        session.activeDistanceMeters = 1385
        session.activeSource = .watch
        session.activeDogIDs = [dogID]
        session.activeDogName = dogName
        session.activePuppyCapMinutes = nil
        session.activePoints = points
        session.activeAverageHeartRate = 104
        if let lastPt = points.last {
            session.latestLocation = CLLocation(latitude: lastPt.latitude, longitude: lastPt.longitude)
        }
        session.activeEvents = [
            WalkEventDTO(
                walkID: walkID,
                type: .pee,
                timestamp: start.addingTimeInterval(points[8].timestampOffsetSeconds),
                latitude: points[8].latitude,
                longitude: points[8].longitude,
                dogID: dogID
            ),
            WalkEventDTO(
                walkID: walkID,
                type: .poop,
                timestamp: start.addingTimeInterval(points[18].timestampOffsetSeconds),
                latitude: points[18].latitude,
                longitude: points[18].longitude,
                stoolScore: 2,
                dogID: dogID,
                note: "理想成型"
            ),
            WalkEventDTO(
                walkID: walkID,
                type: .social,
                timestamp: start.addingTimeInterval(points[26].timestampOffsetSeconds),
                latitude: points[26].latitude,
                longitude: points[26].longitude,
                dogID: dogID,
                reaction: .curious,
                note: "遇到拉布拉多"
            )
        ]
        session.shouldPresentActiveWalk = true
    }

    /// 生成平滑自然的公园散步闭环/半环 WGS-84 GPS 轨迹点。
    private static func makeScenicLoopTrack(
        centerLat: Double,
        centerLon: Double,
        radiusMeters: Double,
        startDate: Date,
        durationSeconds: TimeInterval,
        count: Int,
        arcFraction: Double = 0.96
    ) -> [RoutePoint] {
        let metersPerLat = 111_132.0
        let metersPerLon = 111_320.0 * cos(centerLat * .pi / 180.0)
        var result: [RoutePoint] = []
        result.reserveCapacity(count)

        for i in 0..<count {
            let t = Double(i) / Double(max(1, count - 1))
            let theta = t * (2.0 * .pi * arcFraction) - .pi * 0.35
            let wobble = 1.0 + 0.14 * sin(theta * 3.0) + 0.08 * cos(theta * 2.0)
            let dx = radiusMeters * wobble * cos(theta)
            let dy = radiusMeters * 0.68 * wobble * sin(theta)
            let lat = centerLat + dy / metersPerLat
            let lon = centerLon + dx / metersPerLon
            let offset = durationSeconds * t
            result.append(RoutePoint(timestampOffsetSeconds: offset, latitude: lat, longitude: lon, horizontalAccuracy: 5.0))
        }
        return result
    }

    /// 用原生 CoreGraphics 绘制可爱极简矢量犬只头像，避免截图里出现空白占位图。
    private static func makeDogAvatarJPEG(
        bgHex: UInt32,
        earHex: UInt32,
        faceHex: UInt32,
        accentHex: UInt32,
        isBorderCollie: Bool
    ) -> Data? {
        let size = CGSize(width: 240, height: 240)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            func color(_ hex: UInt32) -> UIColor {
                UIColor(
                    red: CGFloat((hex >> 16) & 0xFF) / 255,
                    green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255,
                    alpha: 1
                )
            }

            color(bgHex).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // 耳朵
            color(earHex).setFill()
            let leftEar = UIBezierPath()
            leftEar.move(to: CGPoint(x: 56, y: 112))
            leftEar.addQuadCurve(to: CGPoint(x: 78, y: 38), controlPoint: CGPoint(x: 42, y: 54))
            leftEar.addQuadCurve(to: CGPoint(x: 112, y: 82), controlPoint: CGPoint(x: 102, y: 46))
            leftEar.close()
            leftEar.fill()

            let rightEar = UIBezierPath()
            rightEar.move(to: CGPoint(x: 184, y: 112))
            rightEar.addQuadCurve(to: CGPoint(x: 162, y: 38), controlPoint: CGPoint(x: 198, y: 54))
            rightEar.addQuadCurve(to: CGPoint(x: 128, y: 82), controlPoint: CGPoint(x: 138, y: 46))
            rightEar.close()
            rightEar.fill()

            // 头部底色
            color(isBorderCollie ? earHex : faceHex).setFill()
            UIBezierPath(ovalIn: CGRect(x: 48, y: 68, width: 144, height: 136)).fill()

            // 额头/脸颊白斑
            UIColor.white.setFill()
            if isBorderCollie {
                let blaze = UIBezierPath(roundedRect: CGRect(x: 108, y: 74, width: 24, height: 74), cornerRadius: 12)
                blaze.fill()
                UIBezierPath(ovalIn: CGRect(x: 72, y: 128, width: 96, height: 72)).fill()
            } else {
                UIBezierPath(ovalIn: CGRect(x: 76, y: 130, width: 88, height: 68)).fill()
                UIBezierPath(roundedRect: CGRect(x: 111, y: 84, width: 18, height: 54), cornerRadius: 9).fill()
            }

            // 眼睛与高光
            color(accentHex).setFill()
            UIBezierPath(ovalIn: CGRect(x: 80, y: 112, width: 16, height: 18)).fill()
            UIBezierPath(ovalIn: CGRect(x: 144, y: 112, width: 16, height: 18)).fill()
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 84, y: 115, width: 5, height: 5)).fill()
            UIBezierPath(ovalIn: CGRect(x: 148, y: 115, width: 5, height: 5)).fill()

            // 腮红
            UIColor(red: 1.0, green: 0.62, blue: 0.56, alpha: 0.45).setFill()
            UIBezierPath(ovalIn: CGRect(x: 62, y: 138, width: 22, height: 12)).fill()
            UIBezierPath(ovalIn: CGRect(x: 156, y: 138, width: 22, height: 12)).fill()

            // 鼻子与微笑
            color(accentHex).setFill()
            UIBezierPath(roundedRect: CGRect(x: 109, y: 142, width: 22, height: 15), cornerRadius: 7).fill()

            color(accentHex).setStroke()
            let smile = UIBezierPath()
            smile.lineWidth = 4
            smile.lineCapStyle = .round
            smile.move(to: CGPoint(x: 120, y: 157))
            smile.addLine(to: CGPoint(x: 120, y: 166))
            smile.move(to: CGPoint(x: 104, y: 165))
            smile.addQuadCurve(to: CGPoint(x: 120, y: 167), controlPoint: CGPoint(x: 112, y: 175))
            smile.addQuadCurve(to: CGPoint(x: 136, y: 165), controlPoint: CGPoint(x: 128, y: 175))
            smile.stroke()
        }
        return img.jpegData(compressionQuality: 0.88)
    }
}
#endif
