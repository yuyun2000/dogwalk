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
    @State private var forceImportOverlaps = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("文件概览") {
                    LabeledContent("文件名", value: preview.sourceFilename)
                    LabeledContent("类型", value: preview.isFullBackup ? "备份恢复" : "单次 / 外部记录导入")
                    if preview.isFullBackup && preview.sourceFilename.contains("-of-") {
                        Text("本次仅恢复所选分卷。请按编号逐个导入全部文件。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("新增遛狗记录", value: "\(preview.newWalkCount) 条")
                    if preview.duplicateWalkCount > 0 {
                        LabeledContent("疑似重复记录", value: "\(preview.duplicateWalkCount) 条")
                            .foregroundStyle(.secondary)
                        if !preview.isFullBackup {
                            Toggle("仍强制导入时间重叠的记录", isOn: $forceImportOverlaps)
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

                if preview.isFullBackup && preview.envelope.settings != nil {
                    Section {
                        Toggle("同时恢复常住地、主题布局与提醒设置", isOn: $restoreSettings)
                    } footer: {
                        Text("全量备份恢复将自动保留文件内每条记录原本的狗狗、遛狗人与数据来源，不会覆写多狗归属。")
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
            .onAppear {
                // 多犬家庭由用户选择，避免把外部记录默认分配给第一只。
                if preview.needsDogAssignment, dogs.count == 1, let firstDog = dogs.first {
                    selectedDogIDs = [firstDog.id]
                }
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
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(preview.isFullBackup ? "确认恢复" : "确认导入") {
                        let overrideWalker = preview.isFullBackup ? nil : walkers.first { $0.id == selectedWalkerID }
                        let overrideDogs: [UUID]? = (preview.isFullBackup || selectedDogIDs.isEmpty) ? nil : Array(selectedDogIDs)
                        do {
                            let count = try TransferImportExportService.commitImport(
                                envelope: preview.envelope,
                                overrideDogIDs: overrideDogs,
                                overrideWalker: overrideWalker,
                                restoreSettings: preview.isFullBackup && restoreSettings,
                                forceImportTimeOverlaps: forceImportOverlaps,
                                context: context
                            )
                            session.statusBanner = preview.isFullBackup ? "已恢复这个文件，新增 \(count) 条遛狗记录" : "已导入 \(count) 条新遛狗记录"
                            session.afterDataChanged(context: context)
                            dismiss()
                        } catch {
                            importError = "写入数据库失败：\(error.localizedDescription)"
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
