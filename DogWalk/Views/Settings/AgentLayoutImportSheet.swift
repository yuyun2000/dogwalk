import DogWalkCore
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Paste and file import share a single preview. Only the confirm button commits a layout.
struct AgentLayoutImportSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @State private var rawText: String = ""
    @State private var parsedResult: ParsedAgentLayoutResult?
    @State private var parseError: String?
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
                            parseError = "剪贴板里没有文字。请先复制 AI 的回复，或试用示例。"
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
                            Button("试用示例", systemImage: "paintpalette") { replaceInput(AppSettingsStore.themeExample) }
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
                        .frame(height: 114)
                        .padding(8)
                        .background(palette.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.cardBorder))

                    if let parseError {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("暂时无法导入", systemImage: "exclamationmark.triangle")
                                .font(.subheadline.bold())
                            Text(parseError)
                                .textSelection(.enabled)
                            Text("可以让 AI 只返回一个配色对象，或照下面的例子修改。")
                            Text(verbatim: AppSettingsStore.themeExample)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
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
            .scrollDismissesKeyboard(.interactively)
            .tint(palette.accent)
            .dogWalkCanvas(palette)
            .navigationTitle("预览 AI 主题")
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
                    replaceInput(AppSettingsStore.themeExample)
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
                guard !rawText.isEmpty, parsedResult == nil else { return }
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                guard !Task.isCancelled else { return }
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
        let enabledModules = result.layout.phoneHomeModules.filter(\.enabled)
        let customCardCount = result.layout.customCards?.count ?? 0
        let visibleTabs = result.layout.effectiveNavigationTabs.filter(\.enabled)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("主题预览", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.green)
                Spacer()
                Text("来自 \(result.designerName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // 真实色板与材质迷你样板卡
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.layout.phoneChrome?.homeTitle ?? "带狗去")
                            .font(.headline.bold())
                            .foregroundStyle(previewPalette.primaryText)
                        Text(result.layout.customGreeting ?? "设计风格：\(previewPalette.themeDisplayName)")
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
            .padding(12)
            .background {
                if let end = previewPalette.canvasGradientEnd {
                    LinearGradient(colors: [previewPalette.canvas, end], startPoint: .top, endPoint: .bottom)
                } else {
                    previewPalette.canvas
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(previewPalette.cardBorder, lineWidth: 1))
            .fontDesign(previewPalette.fontDesign)

            let current = settings.uiLayout
            let changesWatch = result.layout.watchLayout != current.watchLayout
            let changesHome = result.layout.phoneHomeModules != current.phoneHomeModules
                || result.layout.customCards != current.customCards || result.layout.phoneChrome != current.phoneChrome
                || result.layout.customGreeting != current.customGreeting || result.layout.agentBriefing != current.agentBriefing
            let changesTabs = result.layout.effectiveNavigationTabs != current.effectiveNavigationTabs
                || result.layout.defaultTab != current.defaultTab

            VStack(alignment: .leading, spacing: 6) {
                if let note = result.summaryNote, !note.isEmpty {
                    Text(note)
                }
                if changesTabs {
                    Text("导航栏 · \(visibleTabs.map { $0.customTitle ?? $0.kind.defaultTitle }.joined(separator: " / "))")
                }
                if changesHome {
                    Text("首页 · \(enabledModules.count) 个模块，\(customCardCount) 张自定义卡片")
                }
                if changesWatch {
                    Text("手表 · \(result.layout.watchLayout.effectivePageOrder.map(\.displayName).joined(separator: " → "))")
                }
                Text(changesWatch ? "确认后将同步手表布局，可在主题页撤销。" : "手表布局不变，可在主题页撤销。")
            }
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            Button {
                settings.applyAgentLayout(result.layout, designer: result.designerName)
                session.syncDogsCatalogToWatch()
                AgentExportService.shared.scheduleSync(context: context, settings: settings)
                dismiss()
            } label: {
                Label("应用此主题", systemImage: "sparkles")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(palette.onAccent)
            }
            .buttonStyle(.plain)
        }
    }
}
