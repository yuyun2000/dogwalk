import DogWalkCore
import SwiftData
import SwiftUI
import UIKit

/// 外观主题与 AI 界面定制主台（清爽分层：顶部「复制提示词 ↔ 粘贴 AI 方案」，中部主题与材质，底部 3 个二级编排入口）。
struct ThemeAndLayoutSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \SocialItemEntity.sortOrder) private var socialItems: [SocialItemEntity]

    @State private var showPasteImportSheet = false
    @State private var showResetConfirm = false
    @State private var copiedPrompt = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    /// 排除 `updatedAt` 的结构签名，用于去重同步 Watch 与 Agent 目录。
    private var layoutChangeKey: String {
        let layout = settings.uiLayout
        let mods = layout.phoneHomeModules.map { "\($0.id):\($0.enabled):\($0.columnSpan ?? 2)" }.joined(separator: ",")
        let btns = layout.watchLayout.quickButtons.map(\.rawValue).joined(separator: ",")
        let metrics = layout.watchLayout.primaryMetrics.map(\.rawValue).joined(separator: ",")
        let socials = layout.watchLayout.quickSocialTitles.joined(separator: ",")
        let tokensKey = [
            layout.themeTokens?.customThemeName ?? "",
            layout.themeTokens?.appearance?.rawValue ?? "",
            layout.themeTokens?.surfaceStyle?.rawValue ?? "",
            layout.themeTokens?.typography?.rawValue ?? "",
            layout.themeTokens?.density?.rawValue ?? "",
            "\(layout.themeTokens?.cardCornerRadius ?? -1)"
        ].joined(separator: ":")
        let tabsKey = layout.effectiveNavigationTabs.map { "\($0.kind.rawValue):\($0.enabled):\($0.customTitle ?? "")" }.joined(separator: ",")
        let customCardsKey = (layout.customCards ?? []).map(\.id).joined(separator: ",")
        return [
            layout.theme.rawValue,
            layout.customAccentHex ?? "",
            layout.cornerStyle.rawValue,
            layout.customGreeting ?? "",
            layout.agentBriefing?.title ?? "",
            layout.agentBriefing?.message ?? "",
            mods,
            tokensKey,
            tabsKey,
            customCardsKey,
            "\(layout.watchLayout.defaultActivePage)",
            btns,
            metrics,
            layout.watchLayout.idleTipText ?? "",
            socials
        ].joined(separator: "|")
    }

    private var surfaceStyleBinding: Binding<AgentSurfaceStyle> {
        Binding(
            get: { settings.uiLayout.themeTokens?.surfaceStyle ?? .warmPaper },
            set: { newVal in
                var tokens = settings.uiLayout.themeTokens ?? AgentThemeTokens()
                tokens.surfaceStyle = newVal
                settings.uiLayout.themeTokens = tokens
            }
        )
    }

    private var typographyBinding: Binding<AgentTypographyStyle> {
        Binding(
            get: { settings.uiLayout.themeTokens?.typography ?? .modernSans },
            set: { newVal in
                var tokens = settings.uiLayout.themeTokens ?? AgentThemeTokens()
                tokens.typography = newVal
                settings.uiLayout.themeTokens = tokens
            }
        )
    }

    private var densityBinding: Binding<AgentLayoutDensity> {
        Binding(
            get: { settings.uiLayout.themeTokens?.density ?? .comfortable },
            set: { newVal in
                var tokens = settings.uiLayout.themeTokens ?? AgentThemeTokens()
                tokens.density = newVal
                settings.uiLayout.themeTokens = tokens
            }
        )
    }

    private var appearanceBinding: Binding<AgentAppearanceMode> {
        Binding(
            get: { settings.uiLayout.themeTokens?.appearance ?? (settings.uiLayout.theme == .ultraNight ? .dark : .system) },
            set: { newVal in
                var tokens = settings.uiLayout.themeTokens ?? AgentThemeTokens()
                tokens.appearance = newVal
                settings.uiLayout.themeTokens = tokens
            }
        )
    }

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            // 短提示词不带出当前配置。布局字段可按需从在线指南读取。
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(palette.accent)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前主题：\(palette.themeDisplayName)")
                                .font(.subheadline.weight(.bold))
                            Text(settings.uiLayout.designedBy.map { "由「\($0)」设计 · \(ChineseFormat.dateTime(settings.uiLayout.updatedAt))" } ?? "内置预设 / 手动配置")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            Circle().fill(palette.canvas).frame(width: 14, height: 14).overlay(Circle().stroke(palette.cardBorder, lineWidth: 1))
                            Circle().fill(palette.card).frame(width: 14, height: 14).overlay(Circle().stroke(palette.cardBorder, lineWidth: 1))
                            Circle().fill(palette.accent).frame(width: 14, height: 14)
                            Circle().fill(palette.secondaryAccent).frame(width: 14, height: 14)
                        }
                    }

                    Text("把提示词发给豆包等 AI，末尾加一个风格词，比如「奶茶」。复制整段回复回来，预览满意再应用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                    actions {
                        Button {
                            UIPasteboard.general.string = settings.agentDesignPromptGuide
                            copiedPrompt = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copiedPrompt = false
                            }
                        } label: {
                            Label(copiedPrompt ? "已复制" : "复制提示词", systemImage: copiedPrompt ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(palette.innerChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(palette.primaryText)
                        }
                        .buttonStyle(.plain)

                        Button {
                            showPasteImportSheet = true
                        } label: {
                            Label("粘贴并预览", systemImage: "doc.on.clipboard.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(palette.onAccent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                Link(destination: AppSettingsStore.themeGuideURL) {
                    Label("设计指南与示例", systemImage: "book")
                }

                if settings.previousUILayout != nil {
                    Button {
                        if settings.revertToPreviousUILayout() {
                            commitLayoutChange()
                        }
                    } label: {
                        Label("撤销上次主题或布局修改", systemImage: "arrow.uturn.backward.circle")
                    }
                }
            } header: {
                Text("用 AI 设计主题")
            }

            // 2. 内置主题画廊与视觉材质
            Section("视觉主题与材质") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(AppThemePreset.allCases) { preset in
                        themeSwatchCard(preset)
                    }
                }
                .padding(.vertical, 6)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

                Picker("明暗外观", selection: appearanceBinding) {
                    ForEach(AgentAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("卡片材质", selection: surfaceStyleBinding) {
                    ForEach(AgentSurfaceStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Picker("字体气质", selection: typographyBinding) {
                    ForEach(AgentTypographyStyle.allCases) { typo in
                        Text(typo.displayName).tag(typo)
                    }
                }
                Picker("排版密度", selection: densityBinding) {
                    ForEach(AgentLayoutDensity.allCases) { dens in
                        Text(dens.displayName).tag(dens)
                    }
                }
                Picker("卡片圆角", selection: $bindSettings.uiLayout.cornerStyle) {
                    ForEach(CardCornerStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
            }

            // 3. 分层结构编排入口（干净整洁，告别超长单页）
            Section("元素与位置精细编排") {
                NavigationLink {
                    PhoneHomeModulesSettingsView()
                } label: {
                    let enabledCount = settings.uiLayout.phoneHomeModules.filter(\.enabled).count
                    let customCount = settings.uiLayout.customCards?.count ?? 0
                    LabeledContent("iPhone 首页模块与卡片") {
                        Text(customCount > 0 ? "启用 \(enabledCount) 项 · \(customCount) 张 AI 卡" : "启用 \(enabledCount) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink {
                    NavigationTabsSettingsView()
                } label: {
                    let tabs = settings.uiLayout.effectiveNavigationTabs.filter(\.enabled)
                    LabeledContent("底部导航 Tab 栏") {
                        Text(tabs.map { $0.customTitle ?? $0.kind.defaultTitle }.joined(separator: " / "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                NavigationLink {
                    WatchLayoutSettingsView(socialItems: socialItems)
                } label: {
                    LabeledContent("Apple Watch 界面编排") {
                        Text("\(settings.uiLayout.watchLayout.quickButtons.count) 个打点键")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button("恢复默认温馨主题与布局", role: .destructive) {
                    showResetConfirm = true
                }
            }
        }
        .navigationTitle("主题与 AI 界面定制")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPasteImportSheet) {
            AgentLayoutImportSheet()
        }
        #if DEBUG
        .task {
            if DogWalkModelContainer.isStoreDemoMode, StoreDemoFixtureLoader.requestedScreen == "themeImport" {
                showPasteImportSheet = true
            }
        }
        #endif
        .onChange(of: layoutChangeKey) { _, _ in
            commitLayoutChange()
        }
        .confirmationDialog("恢复默认主题与手机/手表布局？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                settings.resetUILayoutToDefault()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func themeSwatchCard(_ preset: AppThemePreset) -> some View {
        let previewPalette = DogWalkThemePalette.resolve(
            spec: AgentUILayoutSpec(theme: preset, cornerStyle: .cozy),
            systemScheme: preset == .ultraNight ? .dark : .light
        )
        let selected = settings.uiLayout.theme == preset && settings.uiLayout.themeTokens?.lightPalette == nil && settings.uiLayout.themeTokens?.darkPalette == nil

        return Button {
            settings.previousUILayout = settings.uiLayout
            settings.uiLayout.theme = preset
            settings.uiLayout.customAccentHex = nil
            settings.uiLayout.designedBy = nil
            if var tokens = settings.uiLayout.themeTokens {
                tokens.customThemeName = nil
                tokens.lightPalette = nil
                tokens.darkPalette = nil
                tokens.appearance = (preset == .ultraNight ? .dark : .system)
                settings.uiLayout.themeTokens = tokens
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(previewPalette.accent).frame(width: 18, height: 18)
                    Circle().fill(previewPalette.secondaryAccent).frame(width: 14, height: 14)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(previewPalette.accent)
                    }
                }
                Text(preset.displayName)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(previewPalette.primaryText)
                Text(preset.subtitle)
                    .font(.caption2)
                    .foregroundStyle(previewPalette.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(previewPalette.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? previewPalette.accent : previewPalette.cardBorder, lineWidth: selected ? 2.2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func commitLayoutChange() {
        settings.uiLayout.updatedAt = .now
        session.syncDogsCatalogToWatch()
        AgentExportService.shared.scheduleSync(context: context, settings: settings)
    }
}

// MARK: - 二级编排页 A：iPhone 首页模块、AI 卡片与问候

struct PhoneHomeModulesSettingsView: View {
    @Environment(AppSettingsStore.self) private var settings
    @State private var greetingDraft = ""

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            if let cards = settings.uiLayout.customCards, !cards.isEmpty {
                Section("AI 原创自定义卡片（\(cards.count)）") {
                    ForEach(cards) { card in
                        HStack {
                            Image(systemName: card.icon ?? "sparkles")
                                .foregroundStyle(card.accentHex.flatMap { Color(hex: $0) } ?? Color.accentColor)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.title).font(.subheadline.weight(.medium))
                                Text("模板：\(card.template.rawValue) · \(card.items.count) 项")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除", role: .destructive) {
                                removeCustomCard(id: card.id)
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            Section {
                ForEach($bindSettings.uiLayout.phoneHomeModules) { $mod in
                    HStack {
                        Toggle(moduleTitle(mod), isOn: $mod.enabled)
                        if mod.columnSpan == 1 {
                            Text("双列")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { from, to in
                    settings.uiLayout.phoneHomeModules.move(fromOffsets: from, toOffset: to)
                }
            } header: {
                HStack {
                    Text("模块显隐与顺序")
                    Spacer()
                    EditButton().font(.caption)
                }
            } footer: {
                Text("支持点右上角编辑后上下拖拽排序；AI 还可通过 `columnSpan: 1` 让相邻卡片双列并排，或用 `hiddenElements` 隐藏子元素。")
            }

            Section("个性化问候与贴士卡") {
                HStack {
                    TextField("自定义首页问候（留空按早中晚自动问候）", text: $greetingDraft)
                        .submitLabel(.done)
                        .onSubmit { applyGreeting() }
                    if greetingDraft != (settings.uiLayout.customGreeting ?? "") {
                        Button("应用") { applyGreeting() }
                            .font(.caption.weight(.semibold))
                    }
                }
                if let briefing = settings.uiLayout.agentBriefing {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前贴士：\(briefing.title)").font(.caption.weight(.semibold))
                        Text(briefing.message).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("清除当前贴士卡", role: .destructive) {
                        settings.uiLayout.agentBriefing = nil
                    }
                }
            }
        }
        .navigationTitle("首页模块编排")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { greetingDraft = settings.uiLayout.customGreeting ?? "" }
        .onDisappear { applyGreeting() }
    }

    private func moduleTitle(_ mod: PhoneHomeModuleConfig) -> String {
        if mod.kind == .customCard,
           let cid = mod.customCardID,
           let card = settings.uiLayout.customCards?.first(where: { $0.id == cid }) {
            return "✨ \(card.title)"
        }
        return mod.customTitle ?? mod.kind.displayName
    }

    private func removeCustomCard(id: String) {
        var cards = settings.uiLayout.customCards ?? []
        cards.removeAll { $0.id == id }
        settings.uiLayout.customCards = cards.isEmpty ? nil : cards
        settings.uiLayout.phoneHomeModules.removeAll { $0.kind == .customCard && $0.customCardID == id }
    }

    private func applyGreeting() {
        let trimmed = greetingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = trimmed.isEmpty ? nil : trimmed
        if settings.uiLayout.customGreeting != normalized {
            settings.uiLayout.customGreeting = normalized
        }
    }
}

// MARK: - 二级编排页 B：底部导航 Tab 栏

struct NavigationTabsSettingsView: View {
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        DogWalkForm {
            Section {
                ForEach(settings.uiLayout.effectiveNavigationTabs) { tab in
                    HStack {
                        Image(systemName: tab.customSymbol ?? tab.kind.defaultSymbol)
                            .foregroundStyle(tab.enabled ? Color.accentColor : .secondary)
                            .frame(width: 24)
                        Text(tab.customTitle ?? tab.kind.defaultTitle)
                        Spacer()
                        if tab.kind == .settings {
                            Text("常驻保留")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Toggle("", isOn: Binding(
                                get: { tab.enabled },
                                set: { enabled in
                                    var tabs = settings.uiLayout.effectiveNavigationTabs
                                    if let idx = tabs.firstIndex(where: { $0.kind == tab.kind }) {
                                        tabs[idx].enabled = enabled
                                        settings.uiLayout.navigationTabs = tabs
                                    }
                                }
                            ))
                            .labelsHidden()
                        }
                    }
                }
            } footer: {
                Text("「设置」Tab 会始终保留，防止误隐藏导致无法进入设置页；AI 可进一步自定义 Tab 排序、名称与图标。")
            }
        }
        .navigationTitle("底部导航 Tab 栏")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 二级编排页 C：Apple Watch 界面编排

struct WatchLayoutSettingsView: View {
    let socialItems: [SocialItemEntity]

    @Environment(AppSettingsStore.self) private var settings
    @State private var watchIdleTipDraft = ""

    var body: some View {
        @Bindable var bindSettings = settings

        DogWalkForm {
            Section("默认页与主屏指标") {
                Picker("开遛默认页面", selection: $bindSettings.uiLayout.watchLayout.defaultActivePage) {
                    ForEach(Array(settings.uiLayout.watchLayout.effectivePageOrder.enumerated()), id: \.offset) { idx, page in
                        Text("第 \(idx + 1) 屏 · \(page.displayName)").tag(idx)
                    }
                }

                ForEach(WatchMetricKind.allCases) { metric in
                    let isOn = settings.uiLayout.watchLayout.primaryMetrics.contains(metric)
                    Toggle("主屏指标：\(metric.displayName)", isOn: Binding(
                        get: { isOn },
                        set: { enabled in
                            var list = settings.uiLayout.watchLayout.primaryMetrics
                            if enabled, !list.contains(metric) {
                                list.append(metric)
                            } else if !enabled, list.count > 1 {
                                list.removeAll { $0 == metric }
                            }
                            settings.uiLayout.watchLayout.primaryMetrics = list
                        }
                    ))
                }
            }

            Section("快捷打点按钮与社会化置顶") {
                ForEach(WatchQuickButtonKind.allCases) { kind in
                    let isOn = settings.uiLayout.watchLayout.quickButtons.contains(kind)
                    Toggle("打点按钮：\(kind.displayName)", isOn: Binding(
                        get: { isOn },
                        set: { enabled in
                            var list = settings.uiLayout.watchLayout.quickButtons
                            if enabled, !list.contains(kind) {
                                list.append(kind)
                            } else if !enabled, list.count > 1 {
                                list.removeAll { $0 == kind }
                            }
                            settings.uiLayout.watchLayout.quickButtons = list
                        }
                    ))
                }

                NavigationLink {
                    WatchQuickSocialPickerView(socialItems: socialItems)
                } label: {
                    LabeledContent("手表置顶社会化项", value: "\(settings.uiLayout.watchLayout.quickSocialTitles.count) 项")
                }
            }

            Section("待机提示语") {
                HStack {
                    TextField("手表待机提示语（可由 AI 写入）", text: $watchIdleTipDraft)
                        .submitLabel(.done)
                        .onSubmit { applyTip() }
                    if watchIdleTipDraft != (settings.uiLayout.watchLayout.idleTipText ?? "") {
                        Button("应用") { applyTip() }
                            .font(.caption.weight(.semibold))
                    }
                }
            }
        }
        .navigationTitle("Apple Watch 编排")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { watchIdleTipDraft = settings.uiLayout.watchLayout.idleTipText ?? "" }
        .onDisappear { applyTip() }
    }

    private func applyTip() {
        let trimmed = watchIdleTipDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = trimmed.isEmpty ? nil : trimmed
        if settings.uiLayout.watchLayout.idleTipText != normalized {
            settings.uiLayout.watchLayout.idleTipText = normalized
        }
    }
}

struct WatchQuickSocialPickerView: View {
    let socialItems: [SocialItemEntity]

    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        DogWalkList {
            ForEach(socialItems) { item in
                let pinned = settings.uiLayout.watchLayout.quickSocialTitles.contains(item.title)
                Button {
                    var list = settings.uiLayout.watchLayout.quickSocialTitles
                    if pinned {
                        if list.count > 1 { list.removeAll { $0 == item.title } }
                    } else {
                        list.append(item.title)
                    }
                    settings.uiLayout.watchLayout.quickSocialTitles = list
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).foregroundStyle(.primary)
                            Text(item.category).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if pinned {
                            Image(systemName: "pin.fill").foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        }
        .navigationTitle("手表置顶社会化项")
        .navigationBarTitleDisplayMode(.inline)
    }
}
