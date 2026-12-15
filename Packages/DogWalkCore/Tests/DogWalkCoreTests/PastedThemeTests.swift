import Foundation
import Testing
@testable import DogWalkCore

@Suite("手动粘贴主题")
struct PastedThemeTests {
    @Test("简版只替换给出的配色，保留原来的图层、布局和手表")
    func shortTheme() throws {
        let base = AgentUILayoutSpec(
            theme: .oatLatte,
            watchLayout: .init(quickButtons: [.water, .poop], idleHeadline: "出发"),
            themeTokens: .init(
                appearance: .dark, typography: .rounded,
                lightPalette: .init(cardBorderHex: "#C0FFEE"),
                darkPalette: .init(accentHex: "#665544")
            ),
            navigationTabs: [.init(kind: .dogs), .init(kind: .walks)],
            phoneChrome: .init(homeTitle: "散步", toolbarActions: [.logPee])
        ).sanitized()
        let json = ##"{"name":"海盐薄荷","accent":"#14735F","background":"#EFF8F5","card":"#FFFFFF","text":"#163C32"}"##
        let spec = try AgentLayoutJSONExtractor.parse(rawText: json, mergingOnto: base).layout
        let tokens = try #require(spec.themeTokens)
        #expect(tokens.customThemeName == "海盐薄荷")
        #expect(tokens.lightPalette?.accentHex == "#14735F")
        #expect(tokens.lightPalette?.canvasHex == "#EFF8F5")
        #expect(tokens.lightPalette?.primaryTextHex == "#163C32")
        #expect(tokens.lightPalette?.cardHex == "#FFFFFF")
        #expect(tokens.lightPalette?.cardBorderHex == "#C0FFEE")
        #expect(tokens.appearance == .light)
        #expect(tokens.darkPalette == base.themeTokens?.darkPalette)
        #expect(tokens.typography == .rounded)
        #expect(spec.theme == base.theme)
        #expect(spec.watchLayout == base.watchLayout)
        #expect(spec.phoneHomeModules == base.phoneHomeModules)
        #expect(spec.navigationTabs == base.navigationTabs)
        #expect(spec.phoneChrome == base.phoneChrome)
    }

    @Test("识别单套深色、双模式和用户指定外观")
    func appearance() throws {
        let base = AgentUILayoutSpec(themeTokens: .init(
            appearance: .dark, lightPalette: .init(accentHex: "#AA2222"), darkPalette: .init(accentHex: "#55FFAA")
        ))
        func parse(_ raw: String) throws -> AgentThemeTokens {
            let parsed = try AgentLayoutJSONExtractor.parse(rawText: raw, mergingOnto: base)
            return try #require(parsed.layout.themeTokens)
        }
        let single = try parse(##"{"background":"#122","accent":"#3ae","text":"#fff"}"##)
        #expect(single.appearance == .dark)
        #expect(single.darkPalette?.canvasHex == "#112222")
        #expect(single.darkPalette?.accentHex == "#33AAEE")
        #expect(single.lightPalette == base.themeTokens?.lightPalette)

        let dual = try parse(##"{"background":"#fff","secondaryText":"#444","innerChip":"#eff","dark":{"background":"#000","text":"#fff"}}"##)
        #expect(dual.appearance == .system)
        #expect(dual.darkPalette?.canvasHex == "#000000")
        #expect(dual.lightPalette?.canvasHex == "#FFFFFF")
        #expect(dual.lightPalette?.secondaryTextHex == "#444444")
        #expect(dual.lightPalette?.innerChipHex == "#EEFFFF")

        let explicit = try parse(##"{"appearance":"dark","accent":"#abc"}"##)
        #expect(explicit.darkPalette?.accentHex == "#AABBCC")
        #expect(explicit.lightPalette == base.themeTokens?.lightPalette)
        let accent = try parse(##"{"accent":"#abc"}"##)
        #expect(accent.appearance == .dark)
        #expect(accent.darkPalette?.accentHex == "#AABBCC")
        #expect(accent.lightPalette?.accentHex == "#AABBCC")
    }

    @Test("中英文标点、代码块、注释、单引号、嵌套配色和 JSON 字符串")
    func chatCopy() throws {
        let text = """
        为你设计如下，复制这一段即可。
        ```json
        ｛“主题名”：“海盐，薄荷：｛夏｝”，“配色”：｛“主色”：“＃14735f”， “背景色”：“eefafa”，｝｝
        ```
        """
        let result = try AgentLayoutJSONExtractor.parse(rawText: text)
        #expect(result.layout.themeTokens?.customThemeName == "海盐，薄荷：｛夏｝")
        #expect(result.layout.themeTokens?.lightPalette?.accentHex == "#14735F")
        #expect(result.layout.themeTokens?.lightPalette?.canvasHex == "#EEFAFA")
        let json = """
        {theme: {name: '夜晚', colors: {accent: 'aaaaaa', /* } */ } }, // }
         customGreeting: "去“散步”，看看 {星星}！",}
        """
        let encoded = String(decoding: try JSONEncoder().encode(json), as: UTF8.self)
        let decoded = try AgentLayoutJSONExtractor.parse(rawText: encoded)
        #expect(decoded.layout.themeTokens?.customThemeName == "夜晚")
        #expect(decoded.layout.themeTokens?.lightPalette?.accentHex == "#AAAAAA")
        #expect(decoded.layout.customGreeting == "去“散步”，看看 {星星}！")
    }

    @Test("按旧提示词填写每日贴士时由导入器补足作者和日期")
    func oldGuideBriefing() throws {
        let raw = #"{"designedBy":"测试","agentBriefing":{"title":"出发","message":"别忘了水壶","badge":"今日"}}"#
        let briefing = try AgentLayoutJSONExtractor.parse(rawText: raw).layout.agentBriefing
        #expect(briefing?.message == "别忘了水壶")
        #expect(briefing?.updatedBy == "测试")
        // 存档和自动采纳的协议没有发生变化。
        #expect(throws: DecodingError.self) {
            try DogWalkJSON.makeDecoder().decode(AgentUILayoutSpec.self, from: Data(raw.utf8))
        }
    }

    @Test("旧完整布局、snake_case 包装和嵌套字段可以增量更新")
    func fullLayout() throws {
        let json = """
        {"proposed_by":"设计师","text":"说明","ui_layout":{
            "theme_tokens":{"custom_theme_name":"薄荷","light_palette":{"accent_hex":"#47a"},
                "card_corner_radius":"16","surface_style":"liquid_glass"},
            "phone_home_modules":[{"kind":"recentWalks","column_span":"1"},"quickActions"],
            "navigation_tabs":["dogs",{"kind":"settings","enabled":false}],
            "phone_chrome":{"quick_action_buttons":[{"action":"logWater"}]},
            "watch_layout":{"quick_buttons":["pee","water"]},"watch_page_order":["status"],
            "briefing_title":"遛狗","briefing_message":"带好水壶"
        }}
        """
        let result = try AgentLayoutJSONExtractor.parse(rawText: json)
        let layout = result.layout
        #expect(result.designerName == "设计师")
        #expect(result.summaryNote == "说明")
        #expect(layout.themeTokens?.appearance == nil)
        #expect(layout.themeTokens?.surfaceStyle == .liquidGlass)
        #expect(layout.themeTokens?.cardCornerRadius == 16)
        #expect(layout.themeTokens?.lightPalette?.accentHex == "#4477AA")
        #expect(layout.agentBriefing?.message == "带好水壶")
        #expect(layout.phoneHomeModules.first?.kind == .recentWalks)
        #expect(layout.phoneHomeModules.first?.columnSpan == 1)
        #expect(layout.navigationTabs?.first?.kind == .dogs)
        #expect(layout.navigationTabs?.first(where: { $0.kind == .settings })?.enabled == true)
        #expect(layout.phoneChrome?.quickActionButtons?.first?.action == .logWater)
        #expect(layout.watchLayout.quickButtons == [.pee, .water])
        #expect(layout.watchLayout.effectivePageOrder.contains(.controls))
        let proposal = AgentInboxProposal(proposedBy: "测试", kind: .uiLayout, text: "备注", uiLayout: layout)
        let encoded = String(decoding: try DogWalkJSON.makeEncoder().encode(proposal), as: UTF8.self)
        let copy = try AgentLayoutJSONExtractor.parse(rawText: encoded)
        #expect(copy.designerName == "测试")
        #expect(copy.summaryNote == "备注")
        #expect(copy.layout.themeTokens == layout.themeTokens)
        #expect(copy.layout.watchLayout == layout.watchLayout)
        #expect(copy.layout.phoneHomeModules == layout.phoneHomeModules)
        #expect(copy.layout.phoneChrome == layout.phoneChrome)
    }

    @Test("无法识别、错误字段、未知动作和截断内容不能生成错误预览")
    func actionableErrors() {
        let cases = [
            ("", "复制"), ("{}", "配色"), ("{designedBy:'测试'}", "配色"),
            ("{accent:'#12ggbb'}", "accentHex"), ("{background:'蓝色'}", "#14735F"),
            ("{themeTokens:{darkPalette:{cardHex:'wrong'}}}", "themeTokens.darkPalette.cardHex"),
            ("{themeTokens:{surfaceStyle:'silk'}}", "themeTokens.surfaceStyle"),
            ("{themeTokens:{accentHex:'#ffffff'}}", "themeTokens.accentHex"),
            ("{accent:'#abc',accentHex:'#fff'}", "出现多次"),
            ("{accent:'#abc'} {accent:'#def'}", "多个设计"),
            ("{watchLayout:{quickButtons:['fly']}}", "watchLayout.quickButtons[0]"),
            ("{phoneChrome:{toolbarActions:['unknown']}}", "phoneChrome.toolbarActions[0]"),
            ("{phoneChrome:{quickActionButtons:[{action:'hello'}]}}", "quickActionButtons[0].action"),
            ("{customCards:[{id:'a',title:'A',items:[{action:'bad',label:'test'}]}]}", "items[0].action"),
            ("{customCards:[{id:'a'}]}", "缺少 title"),
            ("{phoneHomeModules:[{title:'1'}]}", "phoneHomeModules[0].title"),
            ("{navigationTabs:[{kind:'dogs',enabled:'oops'}]}", "navigationTabs[0]"),
            ("{themeTokens:{cardCornerRadius:'宽'}}", "themeTokens.cardCornerRadius"),
            ("{accent:'#abc'", "完整"), ("{accent: }", "第 1 行"),
            (String(repeating: "字", count: 90_000), "256 KB")
        ]
        for (raw, hint) in cases {
            do {
                _ = try AgentLayoutJSONExtractor.parse(rawText: raw)
                Issue.record("应拒绝 \(raw.prefix(100))")
            } catch {
                #expect(error.localizedDescription.contains(hint), "缺少提示 \(hint) · \(error.localizedDescription)")
            }
        }
    }
}
