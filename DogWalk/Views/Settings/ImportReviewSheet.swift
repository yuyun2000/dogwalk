import DogWalkCore
import SwiftData
import SwiftUI

struct ImportReviewSheet: View {
    let preview: ImportPreviewSummary

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]

    @State private var selectedDogIDs: Set<UUID> = []
    @State private var selectedWalkerID: UUID?
    @State private var restoreSettings = true
    @State private var restoreMissingHealthLinks = false
    @State private var forceImportOverlaps = false
    @State private var importError: String?
    @State private var importProgress: BackupTransferProgress?
    @State private var importTask: Task<Void, Never>?

    private var isImporting: Bool { importTask != nil }

    var body: some View {
        NavigationStack {
            DogWalkForm {
                if let progress = importProgress {
                    Section("正在处理（可随时取消）") {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: progress.fraction, total: 1.0)
                            HStack {
                                Text(progress.stageText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int((progress.fraction * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("文件概览") {
                    LabeledContent("文件名", value: preview.sourceFilename)
                    LabeledContent("类型", value: preview.isFullBackup ? "备份恢复" : "单次 / 外部记录导入")
                    if let settled = preview.gpxSettled, let walk = preview.envelope.walks.first {
                        LabeledContent("距离", value: ChineseFormat.distance(walk.distanceMeters))
                        Text(settled ? "使用文件中的结算距离与活动时长。" : "按轨迹点重新计算，可能包含暂停和定位漂移，里程与原记录可能不同。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if preview.archiveFormatVersion >= 2 {
                        LabeledContent("格式", value: "v\(preview.archiveFormatVersion) 流式归档（按需读取媒体）")
                    }
                    if preview.mediaEntryCount > 0 {
                        let sizeSuffix = preview.formattedMediaSize.map { "（\($0)）" } ?? ""
                        LabeledContent("包含媒体", value: "\(preview.mediaEntryCount) 项\(sizeSuffix)")
                    }
                    if preview.isFullBackup && preview.sourceFilename.contains("-of-") {
                        Text("这是 v1 分卷备份中的单卷文件。请按编号逐个导入全部文件。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("新增遛狗记录", value: "\(preview.newWalkCount) 条")
                    if preview.duplicateWalkCount > 0 {
                        LabeledContent("已存在 / 疑似重复", value: "\(preview.duplicateWalkCount) 条")
                            .foregroundStyle(.secondary)
                        if !preview.isFullBackup {
                            Toggle("仍强制导入时间重叠的记录", isOn: $forceImportOverlaps)
                                .disabled(isImporting)
                        }
                    }
                    if !preview.envelope.dogs.isEmpty {
                        LabeledContent("包含狗狗档案", value: "\(preview.envelope.dogs.count) 只")
                    }
                    if !preview.envelope.weights.isEmpty {
                        LabeledContent("包含体重记录", value: "\(preview.envelope.weights.count) 条")
                    }
                    if !preview.envelope.trips.isEmpty {
                        LabeledContent("包含旅行日记", value: "\(preview.envelope.trips.count) 篇")
                    }
                    if !preview.envelope.socialItems.isEmpty {
                        LabeledContent("包含社会化清单", value: "\(preview.envelope.socialItems.count) 项")
                    }
                }

                if !preview.recoverableHealthLinkIDs.isEmpty {
                    Section {
                        Toggle("补回 \(preview.recoverableHealthLinkIDs.count) 条记录的健康关联", isOn: $restoreMissingHealthLinks)
                            .disabled(isImporting)
                    } footer: {
                        Text("这些遛狗记录已在本机。开启后会从备份补回缺失的平均心率或训练标识，可能包含你之前删除的信息。仅保存在本机，不覆盖现有关联。")
                    }
                }

                if preview.isFullBackup && preview.envelope.settings != nil {
                    Section {
                        Toggle("同时恢复常住地、主题布局与提醒设置", isOn: $restoreSettings)
                            .disabled(isImporting)
                    } footer: {
                        Text("全量备份恢复将自动保留文件内每条记录原本的狗狗、遛狗人与数据来源，不会覆写多狗归属；Apple 健康补录与心率将严格恢复至本机健康隔离区，不上传 iCloud。")
                    }
                }

                if !preview.isFullBackup {
                    Section {
                        Picker("遛狗人", selection: $selectedWalkerID) {
                            Text("保留文件内原署名").tag(Optional<UUID>.none)
                            ForEach(walkers) { w in
                                Text(w.name).tag(Optional(w.id))
                            }
                        }
                        .disabled(isImporting)

                        ForEach(dogs) { dog in
                            Button {
                                if selectedDogIDs.contains(dog.id) {
                                    selectedDogIDs.remove(dog.id)
                                } else {
                                    selectedDogIDs.insert(dog.id)
                                }
                            } label: {
                                HStack {
                                    Text(dog.name).foregroundStyle(.primary)
                                    Spacer()
                                    if selectedDogIDs.contains(dog.id) {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .disabled(isImporting)
                        }
                    } header: {
                        Text("指定归属（留空则保留文件内原始归属）")
                    } footer: {
                        Text("导入外部 GPX 时建议勾选对应狗狗；若文件本身已包含狗狗归属，可不勾选以保留原归属。")
                    }
                }
            }
            .navigationTitle(preview.isFullBackup ? "恢复备份确认" : "导入确认")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isImporting)
            .onAppear {
                // 多犬家庭由用户选择，避免把外部记录默认分配给第一只。
                if preview.needsDogAssignment, dogs.count == 1, let firstDog = dogs.first {
                    selectedDogIDs = [firstDog.id]
                }
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
            }
            .alert("导入失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isImporting ? "取消恢复" : "取消") {
                        if let task = importTask {
                            task.cancel()
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(preview.isFullBackup ? "确认恢复" : "确认导入") {
                        startAsyncImport()
                    }
                    .fontWeight(.semibold)
                    .disabled(isImporting)
                }
            }
        }
    }

    private func startAsyncImport() {
        let overrideWalker = preview.isFullBackup ? nil : walkers.first { $0.id == selectedWalkerID }
        let overrideDogs: [UUID]? = (preview.isFullBackup || selectedDogIDs.isEmpty) ? nil : Array(selectedDogIDs)
        let shouldRestoreSettings = preview.isFullBackup && restoreSettings
        let shouldRestoreLinks = !preview.recoverableHealthLinkIDs.isEmpty && restoreMissingHealthLinks
        let forceOverlaps = forceImportOverlaps
        let container = context.container

        importProgress = BackupTransferProgress(fraction: 0.01, stageText: "准备开始…")
        importTask = Task {
            defer {
                importTask = nil
            }
            do {
                let outcome = try await TransferImportExportService.commitImportAsync(
                    preview: preview,
                    overrideDogIDs: overrideDogs,
                    overrideWalkerID: overrideWalker?.id,
                    overrideWalkerName: overrideWalker?.name,
                    restoreSettings: shouldRestoreSettings,
                    forceImportTimeOverlaps: forceOverlaps,
                    container: container,
                    restoreMissingHealthLinks: shouldRestoreLinks
                ) { progress in
                    self.importProgress = progress
                }
                session.afterDataChanged(context: context)
                if outcome.cancelled {
                    session.statusBanner = outcome.importedWalkIDs.isEmpty
                        ? "已取消恢复"
                        : "已取消恢复（已完成 \(outcome.importedWalkIDs.count) 条，再次导入同文件将自动续传）"
                } else {
                    let linkSummary = shouldRestoreLinks ? "，补回 \(outcome.restoredHealthLinkCount) 条健康关联" : ""
                    session.statusBanner = preview.isFullBackup
                        ? "已恢复这个备份，新增 \(outcome.importedWalkIDs.count) 条遛狗记录\(linkSummary)"
                        : "已导入 \(outcome.importedWalkIDs.count) 条新遛狗记录"
                }
                dismiss()
            } catch is CancellationError {
                session.afterDataChanged(context: context)
                session.statusBanner = "已取消恢复"
                dismiss()
            } catch {
                importProgress = nil
                importError = "写入数据库失败：\(error.localizedDescription)"
            }
        }
    }
}
