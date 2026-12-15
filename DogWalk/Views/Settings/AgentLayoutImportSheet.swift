import DogWalkCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Paste and file import share a single preview. Only the confirm button commits a layout.
struct AgentLayoutImportSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettingsStore.self) private var settings

    @State private var rawText: String = ""
    @State private var parsedResult: ParsedAgentLayoutResult?
    @State private var parseError: String?
    @State private var pageWidth: CGFloat = 0
    @State private var showJSONFilePicker = false

    @FocusState private var editing: Bool

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button {
                        guard let pasted = UIPasteboard.general.string, !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            parseError = "剪贴板里没有文字。请先复制 AI 的回复，或选择示例。"
                            return
                        }
                        replaceInput(pasted)
                    } label: {
                        Label("粘贴 AI 回复", systemImage: "doc.on.clipboard")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(palette.onAccent)
                    }
                    .buttonStyle(.plain)

                    HStack {
                        Button("选文件", systemImage: "folder") { showJSONFilePicker = true }
                        Spacer()
                        if rawText.isEmpty {
                            Button("配色示例") { replaceInput(AppSettingsStore.themeExample) }
                            Button("布局示例") { replaceInput(AppSettingsStore.layoutExample) }
                        } else {
                            Button("清空") { replaceInput("") }
                        }
                    }
                    .font(.subheadline)
                    .frame(minHeight: 32)

                    TextEditor(text: Binding(get: { rawText }, set: { replaceInput($0, editingText: true) }))
                        .focused($editing)
                        .accessibilityLabel("AI 回复或主题 JSON")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(height: parsedResult == nil || editing ? 114 : 68)
                        .padding(8)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.cardBorder))

                    if let parseError {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("暂时无法导入", systemImage: "exclamationmark.triangle")
                                .font(.subheadline.bold())
                            Text(parseError)
                                .textSelection(.enabled)
                            Text("请让 AI 只返回一份 JSON。也可以清空后试试配色或布局示例。")
                            Link("查看设计指南", destination: AppSettingsStore.themeGuideURL)
                        }
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .warmCard(palette)
                    }
                    if let result = parsedResult, parseError == nil {
                        previewSection(result)
                    } else if parseError == nil {
                        Text("可直接粘贴整段对话回复。解析在本机完成，确认前不会更改界面。")
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(16)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .scrollDismissesKeyboard(.interactively)
            .tint(palette.accent)
            .dogWalkCanvas(palette)
            .navigationTitle("预览主题与布局")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .keyboard) {
                    Button("完成") { editing = false }
                }
            }
            #if DEBUG
            .onAppear {
                if DogWalkModelContainer.isStoreDemoMode, StoreDemoFixtureLoader.requestedScreen == "themeImport" {
                    replaceInput(AppSettingsStore.layoutExample)
                }
            }
            #endif
            .fileImporter(isPresented: $showJSONFilePicker, allowedContentTypes: [.json, .plainText]) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let limit = 256 * 1024
                    guard try file.seekToEnd() <= UInt64(limit) else {
                        parseError = "文件超过 256 KB，请只保留一个主题方案。"
                        return
                    }
                    try file.seek(toOffset: 0)
                    let data = try file.readToEnd() ?? Data()
                    guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                        parseError = "请选择包含文字的 UTF-8 文件。"
                        return
                    }
                    replaceInput(text)
                } catch {
                    parseError = "无法读取文件，请尝试复制其中的文字。"
                }
            }
            .task(id: rawText) {
                guard !rawText.isEmpty, parsedResult == nil, parseError == nil else { return }
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                guard !Task.isCancelled, parseError == nil else { return }
                runParse()
            }
        }
    }

    private func replaceInput(_ text: String, editingText: Bool = false) {
        // Never leave an old, applicable preview under a new or incomplete draft.
        parsedResult = nil
        parseError = nil
        rawText = text
        if !editingText {
            editing = false
            if !text.isEmpty { runParse() }
        }
    }

    private func runParse() {
        do {
            let res = try AgentLayoutJSONExtractor.parse(rawText: rawText, mergingOnto: settings.uiLayout)
            parsedResult = res
            parseError = nil
        } catch {
            parsedResult = nil
            parseError = error.localizedDescription
        }
    }

    private func previewSection(_ result: ParsedAgentLayoutResult) -> some View {
        let previewPalette = DogWalkThemePalette.resolve(spec: result.layout, systemScheme: colorScheme)
        let proposed = result.layout
        let current = settings.uiLayout
        let changesWatch = proposed.watchLayout != current.watchLayout
        let changesHome = proposed.phoneHomeModules != current.phoneHomeModules
            || proposed.customCards != current.customCards || proposed.phoneChrome != current.phoneChrome
            || proposed.customGreeting != current.customGreeting || proposed.agentBriefing != current.agentBriefing
        let changesTabs = proposed.effectiveNavigationTabs != current.effectiveNavigationTabs || proposed.defaultTab != current.defaultTab
        let showsLayout = changesHome || changesTabs

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(showsLayout ? "首页布局预览" : "主题预览", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(palette.accent)
                Spacer()
                Text("来自 \(result.designerName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Group {
                if showsLayout {
                    PhoneLayoutPreview(layout: proposed, palette: previewPalette, pageWidth: pageWidth)
                } else {
                    colorSample(proposed, previewPalette)
                }
            }
            .padding(12)
            .dogWalkCanvas(previewPalette)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(previewPalette.cardBorder))

            VStack(alignment: .leading, spacing: 6) {
                if let note = result.summaryNote, !note.isEmpty {
                    Text(note)
                }
                if changesHome {
                    let previous = current.phoneHomeModules.filter(\.enabled)
                    let enabled = proposed.phoneHomeModules.filter(\.enabled)
                    let hidden = previous.filter { old in !enabled.contains(where: { $0.id == old.id }) }
                    Text("首页模块 \(previous.count) → \(enabled.count) 项，实际显示取决于数据和屏幕宽度。")
                    if proposed.phoneChrome?.toolbarActions != current.phoneChrome?.toolbarActions {
                        Text("首页更多 · \(HomeNavigation(layout: proposed).moreActions.map(\.defaultTitle).joined(separator: "、"))")
                    }
                    ForEach((proposed.phoneChrome?.quickActionButtons ?? []).filter {
                        $0.title != nil && $0.title != $0.action.defaultTitle
                    }) { button in
                        Text("「\(button.title ?? "")」实际操作为\(button.action.defaultTitle)。")
                    }
                    if !hidden.isEmpty {
                        Text("将隐藏 \(hidden.map { $0.previewName(in: current) }.joined(separator: "、"))")
                    }
                }
                if changesTabs {
                    let tabs = proposed.effectiveNavigationTabs.filter(\.enabled)
                    let first = proposed.defaultTab ?? tabs.first?.kind ?? .walks
                    Text("下次启动打开「\(tabs.first { $0.kind == first }?.customTitle ?? first.defaultTitle)」。")
                    let hiddenTabs = proposed.effectiveNavigationTabs.filter { !$0.enabled }.map { $0.kind.defaultTitle }
                    if !hiddenTabs.isEmpty {
                        Text("隐藏的\(hiddenTabs.joined(separator: "和"))可从首页「更多」打开。")
                    }
                }
                if changesWatch {
                    let watch = proposed.watchLayout
                    Text("手表 · \(watch.effectivePageOrder.map(\.displayName).joined(separator: " → "))")
                    Text("打点 · \(watch.quickButtons.map { watch.label(for: $0) }.joined(separator: "、"))")
                }
                Text(changesWatch ? "应用后会同步手表布局，可在主题页撤销。" : "手表布局不变，可在主题页撤销。")
            }
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            Button {
                settings.applyAgentLayout(result.layout, designer: result.designerName)
                dismiss()
            } label: {
                Label(showsLayout || changesWatch ? "应用主题与布局" : "应用此主题", systemImage: "sparkles")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(palette.onAccent)
            }
            .buttonStyle(.plain)
        }
    }

    private func colorSample(_ layout: AgentUILayoutSpec, _ previewPalette: DogWalkThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(layout.phoneChrome?.homeTitle ?? "带狗去")
                        .font(.headline.bold())
                        .foregroundStyle(previewPalette.primaryText)
                    Text(layout.customGreeting ?? "设计风格：\(previewPalette.themeDisplayName)")
                        .font(.caption)
                        .foregroundStyle(previewPalette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                Text(previewPalette.themeDisplayName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(previewPalette.innerChip, in: Capsule())
                    .foregroundStyle(previewPalette.accent)
            }

            HStack(spacing: 8) {
                Text("开始遛狗")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(previewPalette.accent, in: Capsule())
                    .foregroundStyle(previewPalette.onAccent)
                Text(previewPalette.surfaceStyle.displayName)
                    .font(.caption2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(previewPalette.innerChip, in: Capsule())
                    .foregroundStyle(previewPalette.primaryText)
                Text(previewPalette.typography.displayName)
                    .font(.caption2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(previewPalette.innerChip, in: Capsule())
                    .foregroundStyle(previewPalette.secondaryText)
            }
        }
        .warmCard(previewPalette, padding: 14)
    }
}

private extension PhoneHomeModuleConfig {
    func previewName(in layout: AgentUILayoutSpec) -> String {
        if let customTitle { return customTitle }
        switch kind {
        case .greetingHeader: return "问候"
        case .weatherPawTip: return "天气"
        case .agentBriefing: return layout.agentBriefing?.title ?? "贴士"
        case .todayProgressHero: return "今日进度"
        case .quickActions: return "快捷操作"
        case .standalonePotty: return "居家记录"
        case .weeklyOverviewMini: return "本周趋势"
        case .dogProfileMini: return "狗狗档案"
        case .footprintsMini: return "足迹地图"
        case .recentWalks: return "遛狗时间线"
        case .customCard: return layout.customCards?.first { $0.id == customCardID }?.title ?? "自定义卡片"
        }
    }
}

/// A non-interactive miniature. The actual home grid packer and outline draw the proposed rows.
private struct PhoneLayoutPreview: View {
    let layout: AgentUILayoutSpec
    let palette: DogWalkThemePalette
    let pageWidth: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppSettingsStore.self) private var settings

    private var rows: [[PhoneHomeModuleConfig]] {
        let modules = layout.phoneHomeModules.filter { item in
            switch item.kind {
            case .greetingHeader: !(item.isElementHidden("headline") && item.isElementHidden("subtitle"))
            case .agentBriefing: layout.agentBriefing != nil
            case .weatherPawTip: settings.weatherTipEnabled
            default: true
            }
        }
        return PhoneHomeModuleConfig.packedRows(modules, allowsTwoColumns: pageWidth >= 350 && typeSize < .xxLarge)
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(layout.phoneChrome?.homeTitle ?? "带狗去").font(.subheadline.bold())
                Spacer()
                Image(systemName: "ellipsis.circle").accessibilityLabel("更多")
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, items in
                HStack(alignment: .top, spacing: 6) {
                    ForEach(items) { item in
                        if item.kind == .quickActions {
                            actionGroup(item, halfWidth: items.count > 1)
                        } else {
                            card(item)
                        }
                    }
                }
            }
            Divider()
            let tabs = layout.effectiveNavigationTabs.filter(\.enabled)
            HStack(spacing: 4) {
                ForEach(tabs) { tab in
                    VStack(spacing: 2) {
                        Image(systemName: tab.customSymbol ?? tab.kind.defaultSymbol)
                        Text(tab.customTitle ?? tab.kind.defaultTitle).lineLimit(2)
                    }
                    .foregroundStyle(tab.kind == .walks ? palette.accent : palette.secondaryText)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(palette.primaryText)
    }

    private func card(_ item: PhoneHomeModuleConfig) -> some View {
        let custom = layout.customCards?.first { $0.id == item.customCardID }
        let outline = PhoneModuleOutline(shape: item.shape, fallbackRadius: palette.cardRadius * 0.6)
        let isHero = item.kind == .todayProgressHero && item.styleVariant == "hero"
        return HStack(spacing: 6) {
            if item.kind == .todayProgressHero && !item.isElementHidden("ringGauge") {
                Circle().strokeBorder(palette.accent, lineWidth: 3)
                    .frame(width: isHero ? 32 : 18, height: isHero ? 32 : 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.previewName(in: layout)).fontWeight(.semibold)
                if item.kind == .greetingHeader, let greeting = layout.customGreeting, !item.isElementHidden("subtitle") {
                    Text(greeting)
                } else if item.kind == .agentBriefing, let message = layout.agentBriefing?.message {
                    Text(message)
                } else if let card = custom {
                    if let subtitle = card.subtitle { Text(subtitle) }
                    ForEach(Array(card.items.enumerated()), id: \.offset) { _, entry in
                        Text([entry.label, entry.action?.defaultTitle ?? entry.value].compactMap { $0 }.joined(separator: " · "))
                    }
                } else if item.kind == .recentWalks, let count = item.maxItems {
                    Text("最多 \(count) 条")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isHero ? 12 : 7)
        .frame(maxWidth: .infinity)
        .background(custom?.backgroundHex.flatMap { Color(hex: $0) } ?? palette.card, in: outline)
        .overlay(outline.stroke(palette.cardBorder))
    }

    private func actionGroup(_ item: PhoneHomeModuleConfig, halfWidth: Bool) -> some View {
        var config = item
        config.columnSpan = halfWidth ? 1 : 2
        return HomeActions(config: config, buttons: layout.phoneChrome?.quickActionButtons,
                           palette: palette, dogName: nil, recording: false, perform: { _ in })
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityRemoveTraits(.isButton)
            .frame(maxWidth: .infinity)
    }
}
