import Foundation
import Testing
@testable import DogWalkCore

@Suite("首页布局导入、显示与恢复")
struct HomeLayoutTests {
    @Test("简版决定可见顺序与列宽，动作、形状、卡片和底栏可以一起保存")
    func composeHome() throws {
        let sample = """
        {
          "modules": [
            "quickActions",
            {"kind":"todayProgressHero","shape":"chamfered","style":"hero","hide":["avatar"],"title":"今日"},
            {"kind":"weeklyOverviewMini","span":1},
            {"card":"pack","span":1,"shape":"square"},
            {"kind":"recentWalks","limit":3}
          ],
          "cards":[{"id":"pack","title":"出门清单","template":"checklist","items":[{"label":"水壶"}]}],
          "actions":["startWalk",{"action":"logWater","shape":"capsule"}],
          "toolbar":["openStats"], "tabs":["walks","dogs","settings"]
        }
        """
        let layout = try AgentLayoutJSONExtractor.parse(rawText: sample).layout
        let rows = PhoneHomeModuleConfig.packedRows(layout.phoneHomeModules)
        #expect(rows.map { $0.map(\.id) } == [["quickActions"], ["todayProgressHero"], ["weeklyOverviewMini", "custom:pack"], ["recentWalks"]])
        let progress = try #require(layout.phoneHomeModules.first { $0.kind == .todayProgressHero })
        #expect(progress.shape == .chamfered)
        #expect(progress.customTitle == "今日")
        #expect(progress.styleVariant == "hero")
        #expect(progress.isElementHidden("avatar"))
        #expect(layout.phoneHomeModules.first { $0.customCardID == "pack" }?.shape == .square)
        #expect(layout.phoneHomeModules.first { $0.kind == .recentWalks }?.maxItems == 3)
        #expect(layout.phoneChrome?.toolbarActions == [.openStats])
        #expect(layout.phoneChrome?.quickActionButtons?.first?.prominent == true)
        #expect(layout.phoneChrome?.quickActionButtons?.last?.shape == .capsule)
        #expect(layout.effectiveNavigationTabs.filter(\.enabled).map(\.kind) == [.walks, .dogs, .settings])
        #expect(!layout.supportsSimpleHome)

        let data = try DogWalkJSON.makeEncoder().encode(layout)
        let copy = try DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: data).sanitized()
        let pasted = try AgentLayoutJSONExtractor.parse(rawText: String(decoding: data, as: UTF8.self)).layout
        for restored in [copy, pasted, layout.sanitized()] {
            #expect(restored.phoneHomeModules == layout.phoneHomeModules)
            #expect(restored.customCards == layout.customCards)
            #expect(restored.phoneChrome == layout.phoneChrome)
            #expect(restored.navigationTabs == layout.navigationTabs)
        }
    }

    @Test("隐藏的模块保留原配置，新卡片不会越过显式列表插入首页")
    func keepHiddenModules() throws {
        let base = AgentUILayoutSpec(
            phoneHomeModules: [
                .init(kind: .recentWalks, customTitle: "上次散步", maxItems: 3, shape: .rounded),
                .init(kind: .quickActions)
            ],
            watchLayout: .init(quickButtons: [.water]),
            themeTokens: .init(customThemeName: "湖蓝"),
            phoneChrome: .init(homeTitle: "小路", toolbarActions: [.openThemeSettings])
        ).sanitized()
        let value = try AgentLayoutJSONExtractor.parse(rawText: """
          {"modules":["dogProfileMini"],"tabs":["dogs"],"cards":[{"id":"a","title":"新卡片"}],"actions":["logPee"]}
          """, mergingOnto: base).layout
        #expect(value.phoneHomeModules.filter(\.enabled).map(\.kind) == [.quickActions, .dogProfileMini])
        #expect(value.phoneHomeModules.first { $0.customCardID == "a" }?.enabled == false)
        let recent = try #require(value.phoneHomeModules.first { $0.kind == .recentWalks })
        #expect(!recent.enabled)
        #expect(recent.shape == .rounded)
        #expect(recent.customTitle == "上次散步")
        #expect(recent.maxItems == 3)
        #expect(value.effectiveNavigationTabs.filter(\.enabled).map(\.kind) == [.walks, .dogs, .settings])
        #expect(value.phoneChrome?.quickActionButtons?.map(\.action) == [.logPee, .startWalk])
        #expect(value.phoneChrome?.quickActionButtons?.last?.prominent == true)
        #expect(value.phoneChrome?.toolbarActions == [.openThemeSettings])
        #expect(value.phoneChrome?.homeTitle == "小路")
        #expect(value.themeTokens == base.themeTokens)
        #expect(value.watchLayout == base.watchLayout)
        #expect(base.phoneHomeModules.first?.enabled == true)
    }

    @Test("旧版完整 JSON 仍补齐缺少的模块，保留设置与开遛入口")
    func legacyFullLayout() throws {
        let sample = """
        {"phone_home_modules": [
             {"kind":"quickActions","enabled":false,"hidden_elements":["startWalk","pee"]},
             {"kind":"greetingHeader","hidden_elements":["themeBadge"]},
             {"kind":"recentWalks","style_variant":"minimal","shape":"rounded","column_span":1,"max_items":5}],
         "navigation_tabs":[{"kind":"walks","enabled":false},{"kind":"settings","enabled":false}],
         "phone_chrome":{"quick_action_buttons":[{"action":"logWater","shape":"square"}]}}
        """
        let layout = try AgentLayoutJSONExtractor.parse(rawText: sample).layout
        let action = try #require(layout.phoneHomeModules.first { $0.kind == .quickActions })
        #expect(action.enabled)
        #expect(!action.isElementHidden("startWalk"))
        #expect(action.isElementHidden("pee"))
        #expect(layout.phoneHomeModules.first { $0.kind == .recentWalks }?.styleVariant == "minimal")
        #expect(layout.phoneHomeModules.contains { $0.kind == .todayProgressHero && $0.enabled })
        #expect(layout.effectiveNavigationTabs.filter(\.enabled).count == 4)
        #expect(layout.phoneChrome?.quickActionButtons?.map(\.action) == [.logWater, .startWalk])
        #expect(layout.phoneChrome?.quickActionButtons?.first?.shape == .square)
    }

    @Test("仅将相邻且可用的两个半宽项合并，窄屏可显式退回单列")
    func packedRows() {
        let modules: [PhoneHomeModuleConfig] = [
            .init(kind: .dogProfileMini, columnSpan: 1),
            .init(kind: .agentBriefing, enabled: false),
            .init(kind: .footprintsMini, columnSpan: 1),
            .init(kind: .weeklyOverviewMini, columnSpan: 1),
            .init(kind: .quickActions),
            .init(kind: .recentWalks, columnSpan: 1)
        ]
        #expect(PhoneHomeModuleConfig.packedRows(modules).map(\.count) == [2, 1, 1, 1])
        let single = PhoneHomeModuleConfig.packedRows(modules, allowsTwoColumns: false)
        #expect(single.map(\.count) == [1, 1, 1, 1, 1])
        #expect(single.flatMap { $0 } == modules.filter(\.enabled))
        #expect(PhoneHomeModuleConfig.packedRows([]).isEmpty)
    }

    @Test("旧存档中的自由样式与未来外形不能导致整组模块丢失")
    func persistedLayouts() throws {
        let raw = """
        {"phoneHomeModules":[{"kind":"dogProfileMini","enabled":true,"styleVariant":"legacy","shape":"future"},
                             {"kind":"recentWalks","enabled":true,"customTitle":"足迹"}]}
        """
        let old = try DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: Data(raw.utf8)).sanitized()
        let updated = try AgentLayoutJSONExtractor.parse(rawText: "{accent: '27986F'}", mergingOnto: old).layout
        #expect(updated.phoneHomeModules == old.phoneHomeModules)
        #expect(updated.phoneHomeModules.first?.styleVariant == "legacy")
        #expect(updated.phoneHomeModules.first?.shape == nil)
        #expect(updated.phoneHomeModules.dropFirst().first?.customTitle == "足迹")
        var layout = AgentUILayoutSpec()
        layout.phoneHomeModules[0].shape = .chamfered
        #expect(!layout.supportsSimpleHome)
        layout = AgentUILayoutSpec()
        layout.phoneHomeModules[1].styleVariant = "compact"
        #expect(!layout.supportsSimpleHome)
        #expect(!AgentUILayoutSpec(navigationTabs: [.init(kind: .dogs)]).supportsSimpleHome)
    }

    @Test("只更换主题时保留简洁首页偏好，已编排的布局也不被覆盖")
    func paletteOnly() throws {
        let raw = ##"{"name":"霓虹","appearance":"dark","accent":"#00E5FF","background":"#070B14","surfaceStyle":"outlinedMinimal"}"##
        let simple = try AgentLayoutJSONExtractor.parse(rawText: raw).layout
        #expect(simple.supportsSimpleHome)
        #expect(simple.themeTokens?.darkPalette?.accentHex == "#00E5FF")
        #expect(AgentUILayoutSpec(theme: .oatLatte, cornerStyle: .plush).supportsSimpleHome)
        let old = try AgentLayoutJSONExtractor.parse(rawText: """
            {"modules":[{"kind":"quickActions","shape":"rounded"},{"card":"water"}],
             "cards":[{"id":"water","title":"饮水"}],"actions":["startWalk","logWater"],
             "toolbar":["openStats"],"tabs":["walks","settings"],"watchLayout":{"quickButtons":["water"]}}
            """).layout
        let recolored = try AgentLayoutJSONExtractor.parse(rawText: raw, mergingOnto: old).layout
        #expect(!recolored.supportsSimpleHome)
        #expect(recolored.phoneHomeModules == old.phoneHomeModules)
        #expect(recolored.navigationTabs == old.navigationTabs)
        #expect(recolored.phoneChrome == old.phoneChrome)
        #expect(recolored.customCards == old.customCards)
        #expect(recolored.watchLayout == old.watchLayout)
    }

    @Test("工具栏省略时保持原菜单，显式空数组清空默认动作并可存储")
    func emptyToolbar() throws {
        let base = AgentUILayoutSpec(phoneChrome: .init(homeTitle: "散步", toolbarActions: [.openStats]))
        let retained = try AgentLayoutJSONExtractor.parse(rawText: "{actions:['startWalk']}", mergingOnto: base).layout
        #expect(retained.phoneChrome?.toolbarActions == [.openStats])
        let cleared = try AgentLayoutJSONExtractor.parse(rawText: "{toolbar:[]}", mergingOnto: retained).layout
        #expect(cleared.phoneChrome?.toolbarActions == [])
        #expect(cleared.phoneChrome?.homeTitle == "散步")
        #expect(cleared.phoneChrome?.quickActionButtons == retained.phoneChrome?.quickActionButtons)
        let data = try DogWalkJSON.makeEncoder().encode(cleared)
        let copy = try DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: data).sanitized()
        #expect(copy.phoneChrome?.toolbarActions == [])
        #expect(AgentUILayoutSpec.default.sanitized().phoneChrome?.toolbarActions == nil)
    }

    @Test("部分模型在紧凑模式中返回指标列表，保留主指标并说明转换")
    func compactMetrics() throws {
        let draft = try AgentLayoutJSONExtractor.parse(rawText: """
            {"reason":"薄荷","modules":["quickActions"],
             "watchLayout":{"primaryMetrics":["duration","distance"],"compactMetrics":["duration"]}}
            """)
        #expect(draft.layout.watchLayout.primaryMetrics == [.duration, .distance])
        #expect(draft.layout.watchLayout.compactMetrics == true)
        #expect(draft.summaryNote?.hasPrefix("薄荷") == true)
        #expect(draft.summaryNote?.contains("紧凑") == true)
        let empty = try AgentLayoutJSONExtractor.parse(rawText: "{watch_compact_metrics:[]}", mergingOnto: draft.layout)
        #expect(empty.layout.watchLayout.primaryMetrics == [.duration, .distance])
        #expect(empty.layout.watchLayout.compactMetrics == false)
        let regular = try AgentLayoutJSONExtractor.parse(rawText: "{watchLayout:{compactMetrics:true}}")
        #expect(regular.layout.watchLayout.compactMetrics == true)
        #expect(regular.summaryNote == nil)
    }

    @Test("不应用未知选项、重复引用、错误列数或无法显示的动作")
    func unsupportedLayouts() {
        let cases = [
            ("{watchLayout:{compactMetrics:['unknown']}}", "compactMetrics[0]"),
            ("{modules:['unknown']}", "kind"),
            ("{modules:[{kind:'recentWalks',shape:'circle'}]}", "shape"),
            ("{actions:[{action:'logPee',shape:'circle'}]}", "shape"),
            ("{modules:[{kind:'greetingHeader',style:'random'}]}", "styleVariant"),
            ("{modules:[{kind:'greetingHeader',hide:['typo']}]}", "typo"),
            ("{modules:[{kind:'recentWalks',span:3}]}", "列宽"),
            ("{modules:[{kind:'recentWalks',limit:0}]}", "显示条数"),
            ("{modules:[{card:'missing'}]}", "customCardID"),
            ("{modules:['quickActions','quickActions']}", "重复"),
            ("{modules:[],phoneHomeModules:[]}", "出现多次"),
            ("{cards:[{id:'a',title:'A'},{id:'a',title:'B'}]}", "唯一"),
            ("{tabs:['walks','walks']}", "重复"),
            ("{actions:['unknown']}", "action"),
            ("{actions:['logPee','logPee']}", "重复"),
            ("{actions:['logPee','logWater','openStats','logPoop','openSettings','openDogs']}", "startWalk"),
            ("{toolbar:['openStats','openDogs','openFootprints','openSettings','logPee']}", "最多 4")
        ]
        for (json, hint) in cases {
            do {
                _ = try AgentLayoutJSONExtractor.parse(rawText: json)
                Issue.record("不应通过 \(json)")
            } catch {
                #expect(error.localizedDescription.contains(hint), "\(json) 应提示 \(hint)，实际为 \(error.localizedDescription)")
            }
        }
    }
}
