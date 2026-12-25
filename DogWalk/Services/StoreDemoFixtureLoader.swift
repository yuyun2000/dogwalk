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

        // 常住地使用公开公园旁住宅街区坐标（人才公园西，标准 WGS-84，绝不涉及真实私人地址）
        let homeWGS = GeoCoordinate(latitude: 22.513625, longitude: 113.938331)
        settings.setHome(coordinate: homeWGS, label: "人才公园西")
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
        if requestedScreen == "sources" {
            settings.uiLayout.phoneHomeModules = settings.uiLayout.phoneHomeModules.filter { $0.kind == .recentWalks }
        }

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
                updatedAt: now.addingTimeInterval(-12 * 60),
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

        // 3. 预设清晰的 Apple 天气快照（避免未签名模拟器报 WeatherKit 错误，更新时间略早于当前时钟保持一致）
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
            fetchedAt: now.addingTimeInterval(-3 * 60),
            locationLabel: "深圳湾"
        )
        weather.snapshot = demoWeather
        weather.advice = PawHeatAdvisor.evaluate(demoWeather)
        weather.attributionLegalURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")
        weather.lastError = nil

        // 4. 构造近 14 天严格贴合真实公园步道与海滨绿道的散步记录 + 惠州双月湾周末旅行
        let tripID = UUID(uuidString: "22222222-3333-4444-5555-666666660001") ?? UUID()
        var tripWalkIDs: [UUID] = []

        enum TrailKind {
            case talentFullLoop
            case talentNorthEast
            case talentSouthLoop
            case talentWestShort
            case szBayCoastalFull
            case szBayCoastalMid
            case szBayCoastalShort
            case xiangmiLoop
            case xiangmiReverse
            case qianhaiGreenway
            case lianhuaLoop
            case shuangyueBeachRound
            case shuangyueLagoonRound
        }

        struct WalkSpec {
            let daysAgo: Int
            let hour: Int
            let minute: Int
            let recentMinutesAgo: Int?
            let durationMin: Int
            let heartRate: Double
            let source: WalkSource
            let walker: WalkerEntity
            let dogs: [UUID]
            let place: String
            let city: String
            let trail: TrailKind
            let jitterSeed: Int
            let note: String?
            let peeCount: Int
            let poopScore: Int?
            let socialNote: String?
            let isTrip: Bool
        }

        let specs: [WalkSpec] = [
            // 今天（2次：上午人才公园 24m + 近期深圳湾公园海滨绿道 21m = 45/60m -> 75% 进度环）
            // 注意：recentMinutesAgo 锚定为当前时间之前，确保任何时段截屏都不会出现「未来时间」
            WalkSpec(daysAgo: 0, hour: 8, minute: 10, recentMinutesAgo: nil, durationMin: 24, heartRate: 102, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", trail: .talentNorthEast, jitterSeed: 1, note: "晨光特别温柔，沿湖泊碧道绕北岸走了一大段，遇到两只柴犬玩得很开心。", peeCount: 2, poopScore: 2, socialNote: "遇到小型犬", isTrip: false),
            WalkSpec(daysAgo: 0, hour: 13, minute: 0, recentMinutesAgo: 46, durationMin: 21, heartRate: 106, source: .watch, walker: meWalker, dogs: [migaoID, doubaoID], place: "深圳湾公园", city: "深圳市", trail: .szBayCoastalShort, jitterSeed: 2, note: "流花山往小沙山一段绿道微风很舒服，豆包第一次看到海鸥好奇地坐着看了好久。", peeCount: 2, poopScore: 2, socialNote: "草坪野餐人群", isTrip: false),

            // 昨天
            WalkSpec(daysAgo: 1, hour: 7, minute: 50, recentMinutesAgo: nil, durationMin: 35, heartRate: 104, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", trail: .talentFullLoop, jitterSeed: 3, note: "绕湖完整走完一整圈过星光桥，全程不爆冲。", peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 1, hour: 18, minute: 20, recentMinutesAgo: nil, durationMin: 24, heartRate: 108, source: .phone, walker: familyWalker, dogs: [migaoID], place: "香蜜公园", city: "深圳市", trail: .xiangmiLoop, jitterSeed: 4, note: "家人帮忙带去玫瑰园与花蜜湖栈道散步。", peeCount: 3, poopScore: 2, socialNote: "慢跑路人", isTrip: false),
            WalkSpec(daysAgo: 1, hour: 17, minute: 10, recentMinutesAgo: nil, durationMin: 10, heartRate: 96, source: .watch, walker: meWalker, dogs: [doubaoID], place: "深圳人才公园", city: "深圳市", trail: .talentWestShort, jitterSeed: 5, note: "幼犬护膝短训，沿西岸草坪慢走 10 分钟准时结束。", peeCount: 1, poopScore: 2, socialNote: "婴儿车经过", isTrip: false),

            // 2 天前
            WalkSpec(daysAgo: 2, hour: 8, minute: 20, recentMinutesAgo: nil, durationMin: 27, heartRate: 105, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳湾公园", city: "深圳市", trail: .szBayCoastalFull, jitterSeed: 6, note: "从流花山一路走到北湾鹭港，沿途慢慢嗅闻探索。", peeCount: 2, poopScore: 3, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 2, hour: 19, minute: 10, recentMinutesAgo: nil, durationMin: 25, heartRate: 101, source: .watch, walker: meWalker, dogs: [migaoID], place: "前海桂湾公园", city: "深圳市", trail: .qianhaiGreenway, jitterSeed: 7, note: "两岸绿道傍晚很凉快，阳光草坪特别宽敞。", peeCount: 2, poopScore: 2, socialNote: "滑板少年", isTrip: false),

            // 3 天前
            WalkSpec(daysAgo: 3, hour: 8, minute: 10, recentMinutesAgo: nil, durationMin: 26, heartRate: 99, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", trail: .talentSouthLoop, jitterSeed: 8, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),
            WalkSpec(daysAgo: 3, hour: 18, minute: 45, recentMinutesAgo: nil, durationMin: 24, heartRate: 110, source: .watch, walker: meWalker, dogs: [migaoID], place: "深圳湾公园", city: "深圳市", trail: .szBayCoastalMid, jitterSeed: 9, note: "傍晚海风超舒服。", peeCount: 3, poopScore: 2, socialNote: nil, isTrip: false),

            // 4 天前
            WalkSpec(daysAgo: 4, hour: 8, minute: 30, recentMinutesAgo: nil, durationMin: 22, heartRate: 103, source: .watch, walker: meWalker, dogs: [migaoID], place: "莲花山公园", city: "深圳市", trail: .lianhuaLoop, jitterSeed: 10, note: "绕漾日湖与雨林溪谷阴凉步道慢慢逛。", peeCount: 2, poopScore: 3, socialNote: "放风筝人群", isTrip: false),
            WalkSpec(daysAgo: 4, hour: 19, minute: 0, recentMinutesAgo: nil, durationMin: 34, heartRate: 100, source: .phone, walker: familyWalker, dogs: [migaoID], place: "深圳人才公园", city: "深圳市", trail: .talentFullLoop, jitterSeed: 11, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false),

            // 5 天前（双月湾周末旅行 Day 2）
            WalkSpec(daysAgo: 5, hour: 9, minute: 10, recentMinutesAgo: nil, durationMin: 36, heartRate: 112, source: .watch, walker: meWalker, dogs: [migaoID], place: "双月湾海滨栈道", city: "惠州市", trail: .shuangyueBeachRound, jitterSeed: 12, note: "清晨海岸步道几乎没人，米糕吹着海风跑得耳朵都在飞！", peeCount: 3, poopScore: 2, socialNote: "海浪声", isTrip: true),

            // 6 天前（双月湾周末旅行 Day 1）
            WalkSpec(daysAgo: 6, hour: 16, minute: 40, recentMinutesAgo: nil, durationMin: 38, heartRate: 109, source: .watch, walker: meWalker, dogs: [migaoID], place: "双月湾观景海岸", city: "惠州市", trail: .shuangyueLagoonRound, jitterSeed: 13, note: "第一次带米糕自驾看海，抵达民宿放下行李就冲去吹海风。", peeCount: 3, poopScore: 2, socialNote: "自驾长途乘车", isTrip: true),

            // 8 天前
            WalkSpec(daysAgo: 8, hour: 18, minute: 20, recentMinutesAgo: nil, durationMin: 21, heartRate: 105, source: .watch, walker: meWalker, dogs: [migaoID], place: "香蜜公园", city: "深圳市", trail: .xiangmiReverse, jitterSeed: 14, note: nil, peeCount: 2, poopScore: 2, socialNote: nil, isTrip: false)
        ]

        let startOfToday = cal.startOfDay(for: now)
        for spec in specs {
            let start: Date
            if spec.daysAgo == 0, let minsAgo = spec.recentMinutesAgo {
                let candidate = now.addingTimeInterval(-TimeInterval((minsAgo + spec.durationMin) * 60))
                start = max(startOfToday.addingTimeInterval(30 * 60), candidate)
            } else if spec.daysAgo == 0 {
                var comps = cal.dateComponents([.year, .month, .day], from: now)
                comps.hour = spec.hour
                comps.minute = spec.minute
                let scheduled = cal.date(from: comps) ?? now
                let latestAllowed = now.addingTimeInterval(-TimeInterval((spec.durationMin + 95) * 60))
                start = max(startOfToday.addingTimeInterval(10 * 60), min(scheduled, latestAllowed))
            } else {
                guard let baseDay = cal.date(byAdding: .day, value: -spec.daysAgo, to: now) else { continue }
                var comps = cal.dateComponents([.year, .month, .day], from: baseDay)
                comps.hour = spec.hour
                comps.minute = spec.minute
                start = cal.date(from: comps) ?? baseDay
            }
            let end = start.addingTimeInterval(TimeInterval(spec.durationMin * 60))

            let waypoints: [(Double, Double)] = {
                switch spec.trail {
                case .talentFullLoop: return Self.talentLoopWGS
                case .talentNorthEast: return Array(Self.talentLoopWGS[0...24])
                case .talentSouthLoop: return Array(Self.talentLoopWGS[18...34]) + Array(Self.talentLoopWGS[1...6])
                case .talentWestShort: return Array(Self.talentLoopWGS[0...8])
                case .szBayCoastalFull: return Self.szBayNorthWGS
                case .szBayCoastalMid: return Array(Self.szBayNorthWGS[0...14])
                case .szBayCoastalShort: return Array(Self.szBayNorthWGS[2...16])
                case .xiangmiLoop: return Self.xiangmiWGS
                case .xiangmiReverse: return Array(Self.xiangmiWGS.reversed())
                case .qianhaiGreenway: return Self.qianhaiWGS
                case .lianhuaLoop: return Self.lianhuaWGS
                case .shuangyueBeachRound:
                    return Self.shuangyueBeachWGS + Array(Self.shuangyueBeachWGS.dropLast().reversed())
                case .shuangyueLagoonRound:
                    return Self.shuangyueRoadWGS + Array(Self.shuangyueRoadWGS.dropLast().reversed())
                }
            }()

            let points = makePathTrack(
                waypoints: waypoints,
                durationSeconds: TimeInterval(spec.durationMin * 60),
                targetCount: 48,
                jitterSeed: spec.jitterSeed
            )
            let actualDistance = Self.polylineDistanceMeters(points)

            let walkID = UUID()
            if spec.isTrip {
                tripWalkIDs.append(walkID)
            }

            let walk = WalkEntity(
                id: walkID,
                startDate: start,
                endDate: end,
                activeSeconds: spec.durationMin * 60,
                distanceMeters: actualDistance,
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
            if ["stats", "sources", "collarDetail"].contains(requestedScreen ?? "") && spec.jitterSeed == 2 {
                walk.source = .phone
                var sample = DogCollarActivityMetrics(fusedDistanceMeters: 1572, restSeconds: 120,
                    walkSeconds: 923, trotSeconds: 190, sprintSeconds: 12, sprintCount: 3, maxSpeedMPS: 5)
                sample.estimatedSteps = 3510
                sample.wearerID = migaoID
                sample.shakeSeconds = 15
                sample.highIntensitySeconds = 212
                sample.includesStepDistance = true
                if requestedScreen == "collarDetail" {
                    sample.collarOffsetSeconds = 15
                    sample.leashMeters = 3
                    let duration = walk.activeSeconds - 15
                    sample.gaitSamples = Data((0..<duration).map { $0 % 60 < 5 ? UInt8(2) : UInt8(1) })
                    var track = [RoutePoint]()
                    for second in 16...(walk.activeSeconds - 32) {
                        guard let i = points.firstIndex(where: { $0.timestampOffsetSeconds >= Double(second) }), i > 0 else { continue }
                        var a = points[i-1]
                        let b = points[i]
                        let f = (Double(second)-a.timestampOffsetSeconds)/(b.timestampOffsetSeconds-a.timestampOffsetSeconds)
                        a.latitude += (b.latitude-a.latitude)*f
                        a.longitude += (b.longitude-a.longitude)*f + 0.000015
                        a.timestampOffsetSeconds = Double(second)
                        track.append(a)
                    }
                    walk.updateDogRoute(track)
                }
                walk.dogActivity = sample
                walk.dogDistanceMeters = sample.fusedDistanceMeters
                LocalHealthBoundary.upsertLink(walkID: walkID, averageHeartRate: spec.heartRate,
                    helperFixes: 800, fusedFixes: 410, watchPulseCount: 170, in: context)
            } else {
                LocalHealthBoundary.upsertLink(walkID: walkID, averageHeartRate: spec.heartRate, in: context)
            }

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
                note: "带米糕第一次去海边过周末，人少沙软，两天走了 4 公里海景线。",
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
            (21, 3.8), (11, 4.7), (1, 5.6)
        ]
        for (daysAgo, kg) in doubaoWeights {
            let d = cal.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            context.insert(WeightEntryEntity(dogID: doubaoID, date: d, kg: kg, note: daysAgo == 1 ? "食欲超好" : nil))
        }

        // 7. 社会化清单体验（每项累计 3 次正向接触计为达标：豆包 16/40 达标 + 2 项进行中；米糕 28/40 达标）
        let items = ((try? context.fetch(FetchDescriptor<SocialItemEntity>())) ?? []).sorted { $0.sortOrder < $1.sortOrder }
        let reactions: [SocialReaction] = [.calm, .curious, .calm]
        for (idx, item) in items.prefix(18).enumerated() {
            let count = idx < 16 ? 3 : 2
            for rep in 0..<count {
                let day = cal.date(byAdding: .day, value: -((idx + rep * 3) % 18 + 1), to: now) ?? now
                context.insert(SocialExposureEntity(
                    dogID: doubaoID,
                    itemID: item.id,
                    date: day,
                    reaction: reactions[(idx + rep) % reactions.count],
                    note: (idx < 3 && rep == 0) ? "状态自然，给小零食奖励" : nil
                ))
            }
        }
        for (idx, item) in items.prefix(28).enumerated() {
            for rep in 0..<3 {
                let day = cal.date(byAdding: .day, value: -((idx + rep * 4) % 30 + 2), to: now) ?? now
                context.insert(SocialExposureEntity(
                    dogID: migaoID,
                    itemID: item.id,
                    date: day,
                    reaction: .calm
                ))
            }
        }

        _ = PersistenceHelper.save(context, source: "StoreDemoFixtureLoader")

        // 8. 若指定 `--demo-screen=activeWalk`，注入进行中的深圳人才公园实况环湖遛狗
        if requestedScreen == "activeWalk" {
            populateLiveActiveWalkDemo(dogID: migaoID, dogName: "米糕", now: now)
        }
    }

    private static func populateLiveActiveWalkDemo(dogID: UUID, dogName: String, now: Date) {
        let session = WalkSessionManager.shared
        let start = now.addingTimeInterval(-18 * 60 - 42)
        // 沿深圳人才公园凉亭 -> 风帆塔 -> 湖泊碧道 -> 人才功勋墙 -> 百杰山 -> 无忧广场的真实湖畔绿道（约 1.44 km）
        let activeWaypoints = Array(Self.talentLoopWGS[2...21])
        let points = makePathTrack(
            waypoints: activeWaypoints,
            durationSeconds: 1122,
            targetCount: 42,
            jitterSeed: 0
        )
        let actualDistance = Self.polylineDistanceMeters(points)
        let walkID = UUID()
        session.isRecording = true
        session.isPaused = false
        session.activeWalkID = walkID
        session.activeStartDate = start
        session.activeElapsedSeconds = 1122
        session.activeDistanceMeters = actualDistance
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
                timestamp: start.addingTimeInterval(points[9].timestampOffsetSeconds),
                latitude: points[9].latitude,
                longitude: points[9].longitude,
                dogID: dogID
            ),
            WalkEventDTO(
                walkID: walkID,
                type: .poop,
                timestamp: start.addingTimeInterval(points[22].timestampOffsetSeconds),
                latitude: points[22].latitude,
                longitude: points[22].longitude,
                stoolScore: 2,
                dogID: dogID,
                note: "理想成型"
            ),
            WalkEventDTO(
                walkID: walkID,
                type: .social,
                timestamp: start.addingTimeInterval(points[33].timestampOffsetSeconds),
                latitude: points[33].latitude,
                longitude: points[33].longitude,
                dogID: dogID,
                reaction: .curious,
                note: "遇到拉布拉多"
            )
        ]
        session.shouldPresentActiveWalk = true
    }

    // MARK: - 真实公园步道与海岸绿道 WGS-84 基准折线（经高德/Apple Maps 底图实测贴合，绝不入水穿楼）

    /// 深圳人才公园环湖步道（求贤阁 -> 风帆塔 -> 湖泊碧道 -> 人才功勋墙 -> 百杰山 -> 无忧广场 -> 人才星光桥 -> 派桥 -> 求贤阁）
    private static let talentLoopWGS: [(Double, Double)] = [
        (22.511523, 113.939829), (22.512223, 113.939929), (22.512822, 113.940429),
        (22.513521, 113.941028), (22.514020, 113.941327), (22.514620, 113.941527),
        (22.515319, 113.941727), (22.516019, 113.942027), (22.516418, 113.942526),
        (22.516617, 113.943125), (22.516516, 113.943724), (22.516615, 113.944224),
        (22.517114, 113.944424), (22.517914, 113.944923), (22.518412, 113.945522),
        (22.518411, 113.946221), (22.518110, 113.946820), (22.517509, 113.947120),
        (22.516709, 113.947320), (22.515809, 113.947120), (22.515010, 113.946920),
        (22.514410, 113.946621), (22.514111, 113.946321), (22.513211, 113.946122),
        (22.512312, 113.945922), (22.511613, 113.945323), (22.510914, 113.944823),
        (22.510415, 113.944324), (22.510616, 113.943725), (22.510417, 113.943026),
        (22.510119, 113.942127), (22.510120, 113.941328), (22.510522, 113.940429),
        (22.511023, 113.939829), (22.511523, 113.939829)
    ]

    /// 深圳湾公园海滨绿道（流花山公园 -> 后海二桥绿道 -> 观鸟点B -> 小沙山 -> 迷你小沙滩 -> 北湾鹭港）
    private static let szBayNorthWGS: [(Double, Double)] = [
        (22.514006, 113.949017), (22.514705, 113.949517), (22.515605, 113.949517),
        (22.516305, 113.949117), (22.516606, 113.948618), (22.517507, 113.948418),
        (22.518205, 113.949117), (22.519205, 113.949217), (22.520106, 113.948917),
        (22.521006, 113.948817), (22.521805, 113.949217), (22.522404, 113.949916),
        (22.522502, 113.950814), (22.522300, 113.951613), (22.522498, 113.952512),
        (22.522696, 113.953510), (22.522292, 113.955107), (22.521889, 113.956705),
        (22.522086, 113.957903)
    ]

    /// 香蜜公园花蜜湖-玫瑰园-下沙纪念园环线步道
    private static let xiangmiWGS: [(Double, Double)] = [
        (22.549517, 114.016763), (22.549714, 114.017561), (22.550113, 114.018060),
        (22.549512, 114.018459), (22.549011, 114.018758), (22.548411, 114.018559),
        (22.547911, 114.018858), (22.547410, 114.019157), (22.546911, 114.018758),
        (22.547213, 114.018160), (22.546914, 114.017661), (22.547216, 114.016963),
        (22.547617, 114.016663), (22.548016, 114.016963), (22.548315, 114.017362),
        (22.548915, 114.017262), (22.549517, 114.016763)
    ]

    /// 前海桂湾公园两岸骑行与步行绿道
    private static let qianhaiWGS: [(Double, Double)] = [
        (22.524953, 113.895230), (22.525653, 113.894329), (22.526153, 113.893528),
        (22.526853, 113.892828), (22.527552, 113.892027), (22.528052, 113.891126),
        (22.528551, 113.890224), (22.529251, 113.889323), (22.530051, 113.889724),
        (22.529951, 113.890725), (22.529452, 113.891726), (22.528453, 113.893228),
        (22.527753, 113.894429), (22.526853, 113.895330)
    ]

    /// 莲花山公园雨林溪谷-清风道-漾日湖东岸步道
    private static let lianhuaWGS: [(Double, Double)] = [
        (22.552616, 114.057985), (22.553516, 114.058385), (22.554215, 114.058684),
        (22.554915, 114.058485), (22.554713, 114.059583), (22.554511, 114.060882),
        (22.554110, 114.061781), (22.553310, 114.061881), (22.552610, 114.061581),
        (22.552211, 114.060882), (22.552413, 114.059883), (22.552615, 114.058984),
        (22.552616, 114.057985)
    ]

    /// 惠州双月湾西侧海岸绿带步道与东侧内湾滨海路
    private static let shuangyueBeachWGS: [(Double, Double)] = [
        (22.595230, 114.879207), (22.594531, 114.880007), (22.593732, 114.880908),
        (22.593033, 114.881809), (22.592234, 114.882810), (22.591434, 114.883710),
        (22.590535, 114.884611), (22.589636, 114.885412), (22.588936, 114.886212)
    ]
    private static let shuangyueRoadWGS: [(Double, Double)] = [
        (22.596832, 114.881208), (22.596033, 114.882509), (22.595334, 114.883710),
        (22.594635, 114.884911), (22.593736, 114.886012), (22.592836, 114.886812),
        (22.591937, 114.887613), (22.591037, 114.886712), (22.590236, 114.885912)
    ]

    /// 沿真实步道折线按弧长均匀重采样，加入不超过 1.2m 的自然步行 GPS 微起伏（不偏离绿道）。
    private static func makePathTrack(
        waypoints: [(Double, Double)],
        durationSeconds: TimeInterval,
        targetCount: Int,
        jitterSeed: Int
    ) -> [RoutePoint] {
        guard waypoints.count >= 2 else { return [] }
        var cumDist: [Double] = [0]
        for i in 1..<waypoints.count {
            let a = GeoCoordinate(latitude: waypoints[i - 1].0, longitude: waypoints[i - 1].1)
            let b = GeoCoordinate(latitude: waypoints[i].0, longitude: waypoints[i].1)
            cumDist.append(cumDist[i - 1] + GeoMath.distanceMeters(from: a, to: b))
        }
        let total = max(1.0, cumDist.last ?? 1.0)
        let count = max(waypoints.count, targetCount)
        var result: [RoutePoint] = []
        result.reserveCapacity(count)

        for i in 0..<count {
            let frac = Double(i) / Double(count - 1)
            let targetD = total * frac
            var seg = 0
            while seg + 1 < cumDist.count - 1 && cumDist[seg + 1] < targetD {
                seg += 1
            }
            let segLen = max(0.001, cumDist[seg + 1] - cumDist[seg])
            let u = min(1.0, max(0.0, (targetD - cumDist[seg]) / segLen))
            let baseLat = waypoints[seg].0 + (waypoints[seg + 1].0 - waypoints[seg].0) * u
            let baseLon = waypoints[seg].1 + (waypoints[seg + 1].1 - waypoints[seg].1) * u

            // 首尾锚定在原路径点，中段保留 ±1.2 米真实 GPS 采样微波动
            let edgeFade = sin(.pi * frac)
            let phase = Double(i) * 1.17 + Double(jitterSeed) * 2.31
            let dLat = (jitterSeed == 0 ? 0.0 : sin(phase) * 0.000011 * edgeFade)
            let dLon = (jitterSeed == 0 ? 0.0 : cos(phase * 1.23) * 0.000012 * edgeFade)

            result.append(RoutePoint(
                timestampOffsetSeconds: durationSeconds * frac,
                latitude: baseLat + dLat,
                longitude: baseLon + dLon,
                horizontalAccuracy: 4.5
            ))
        }
        return result
    }

    private static func polylineDistanceMeters(_ points: [RoutePoint]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            let a = GeoCoordinate(latitude: points[i - 1].latitude, longitude: points[i - 1].longitude)
            let b = GeoCoordinate(latitude: points[i].latitude, longitude: points[i].longitude)
            total += GeoMath.distanceMeters(from: a, to: b)
        }
        return total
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
