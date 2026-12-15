import DogWalkCore
import SwiftData
import SwiftUI

struct SocializationView: View {
    let dog: DogEntity

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \SocialItemEntity.sortOrder) private var items: [SocialItemEntity]
    @Query(sort: \SocialExposureEntity.date, order: .reverse) private var allExposures: [SocialExposureEntity]

    @State private var selectedCategory: String = "全部"
    @State private var loggingItem: SocialItemEntity?
    @State private var showAddCustomSheet = false
    @State private var showAllPending = false
    @State private var customItemToDelete: SocialItemEntity?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var dogExposures: [SocialExposureEntity] {
        allExposures.filter { $0.dogID == dog.id }
    }

    private var filteredItems: [SocialItemEntity] {
        if selectedCategory == "全部" { return items }
        return items.filter { $0.category == selectedCategory }
    }

    private var pendingExposures: [SocialExposureEntity] {
        let visibleIDs = Set(filteredItems.map(\.id))
        return dogExposures.filter { $0.reaction == .pending && visibleIDs.contains($0.itemID) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(["全部"] + SocializationCatalog.categories, id: \.self) { cat in
                        Button {
                            selectedCategory = cat
                        } label: {
                            Text(cat)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selectedCategory == cat ? palette.accent : palette.card, in: Capsule())
                                .foregroundStyle(selectedCategory == cat ? palette.onAccent : palette.primaryText)
                                .overlay(Capsule().stroke(palette.cardBorder, lineWidth: selectedCategory == cat ? 0 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            DogWalkList(embedded: true) {
                Section {
                    let stage = ExerciseGoalEngine.socializationStage(birthday: dog.birthday)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stage.badgeText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.purple)
                        Text("点项目可记录或修改反应。每项累计 3 次平静或好奇就会点亮。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                let pending = pendingExposures
                if !pending.isEmpty {
                    Section {
                        ForEach(pending.prefix(showAllPending ? pending.count : 3)) { exposure in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(items.first { $0.id == exposure.itemID }?.title ?? "社会化接触")
                                    Text(ChineseFormat.dateTime(exposure.date))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                SocialReactionMenu(exposure: exposure)
                            }
                        }
                        if pending.count > 3 {
                            Button(showAllPending ? "收起" : "查看全部 \(pending.count) 次") {
                                showAllPending.toggle()
                            }
                        }
                    } header: {
                        Text("补记反应 · \(pending.count)")
                    } footer: {
                        Text("想不起来可以跳过。待确认的接触不会计入达标次数。")
                    }
                }

                ForEach(filteredItems) { item in
                    let exps = dogExposures.filter { $0.itemID == item.id }
                    let positiveCount = exps.filter { $0.reaction.isPositive }.count
                    let afraidCount = exps.filter { $0.reaction == .afraid }.count

                    Button {
                        loggingItem = item
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: positiveCount >= 3 ? "checkmark.seal.fill" : "circle")
                                .foregroundStyle(positiveCount >= 3 ? palette.accent : .secondary)
                                .font(.title3)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if !item.builtin {
                                        Text("自定义")
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.innerChip, in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                HStack(spacing: 8) {
                                    Text(item.category)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let latest = exps.first {
                                        Text("最近：\(latest.reaction.displayName) · \(ChineseFormat.shortMonthDay(latest.date))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if afraidCount > 0 {
                                        Text("曾紧张 \(afraidCount) 次")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            Spacer()
                            Text("\(min(positiveCount, 3))/3")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background((positiveCount >= 3 ? palette.accent : Color.secondary).opacity(0.14), in: Capsule())
                                .foregroundStyle(positiveCount >= 3 ? palette.accent : .secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !item.builtin {
                            Button(role: .destructive) {
                                customItemToDelete = item
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .dogWalkCanvas(palette)
        .navigationTitle("\(dog.name) 社会化清单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddCustomSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增自定义社会化项目")
            }
        }
        .sheet(item: $loggingItem) { item in
            LogSocialExposureSheet(dog: dog, item: item)
        }
        .sheet(isPresented: $showAddCustomSheet) {
            AddCustomSocialItemSheet(
                defaultCategory: selectedCategory == "全部" ? (SocializationCatalog.categories.first ?? "人") : selectedCategory,
                nextSortOrder: (items.map(\.sortOrder).max() ?? 40) + 1
            )
        }
        .confirmationDialog(
            "删除自定义项目「\(customItemToDelete?.title ?? "")」？",
            isPresented: Binding(
                get: { customItemToDelete != nil },
                set: { if !$0 { customItemToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let target = customItemToDelete {
                    for exp in allExposures where exp.itemID == target.id {
                        context.delete(exp)
                    }
                    context.delete(target)
                    _ = PersistenceHelper.save(context)
                    session.syncDogsCatalogToWatch()
                    session.afterDataChanged(context: context)
                    customItemToDelete = nil
                }
            }
            Button("取消", role: .cancel) { customItemToDelete = nil }
        }
    }
}

struct AddCustomSocialItemSheet: View {
    let defaultCategory: String
    let nextSortOrder: Int

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session
    @Query private var items: [SocialItemEntity]

    @State private var title = ""
    @State private var category = "人"
    @State private var saveFailed = false
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isDuplicate: Bool {
        items.contains { $0.title.localizedCaseInsensitiveCompare(trimmedTitle) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            DogWalkForm {
                Section("自定义社会化接触项") {
                    TextField("例如：扫地机器人 / 地铁站口 / 电梯镜子", text: $title)
                    if isDuplicate {
                        Text("清单里已有这个名称，请换一个。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("所属分类", selection: $category) {
                        ForEach(SocializationCatalog.categories, id: \.self) { cat in
                            Text(cat).tag(cat)
                        }
                    }
                }
            }
            .navigationTitle("新增自定义项目")
            .navigationBarTitleDisplayMode(.inline)
            .alert("未能添加，请重试", isPresented: $saveFailed) {
                Button("知道了", role: .cancel) {}
            }
            .onAppear {
                category = defaultCategory
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        guard !trimmedTitle.isEmpty, !isDuplicate else { return }
                        let item = SocialItemEntity(category: category, title: trimmedTitle, builtin: false, sortOrder: nextSortOrder)
                        context.insert(item)
                        guard PersistenceHelper.save(context) else {
                            context.delete(item)
                            saveFailed = true
                            return
                        }
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(trimmedTitle.isEmpty || isDuplicate)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct SocialReactionMenu: View {
    let exposure: SocialExposureEntity
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session
    @State private var saveFailed = false

    var body: some View {
        Menu {
            ForEach(SocialReaction.allCases) { choice in
                Button {
                    do {
                        try SocialHistory.update(exposure, reaction: choice, in: context)
                        session.afterDataChanged(context: context)
                    } catch {
                        saveFailed = true
                    }
                } label: {
                    if choice == exposure.reaction {
                        Label(choice.displayName, systemImage: "checkmark")
                    } else {
                        Text(choice.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(exposure.reaction.displayName)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("修改反应，当前为\(exposure.reaction.displayName)")
        .alert("未能保存反应，请重试", isPresented: $saveFailed) {
            Button("知道了", role: .cancel) {}
        }
    }
}

struct LogSocialExposureSheet: View {
    let dog: DogEntity
    let item: SocialItemEntity

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \SocialExposureEntity.date, order: .reverse) private var allExposures: [SocialExposureEntity]

    @State private var reaction: SocialReaction = .calm
    @State private var saveFailed = false
    @State private var note = ""

    private var itemHistory: [SocialExposureEntity] {
        allExposures.filter { $0.dogID == dog.id && $0.itemID == item.id }
    }

    var body: some View {
        NavigationStack {
            DogWalkForm {
                Section("新增接触记录：\(item.title)（\(item.category)）") {
                    Picker("狗狗反应", selection: $reaction) {
                        ForEach(SocialReaction.allCases) { r in
                            Text(r.displayName).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    TextField("备注（可选，例如：离 2 米看了几秒很淡定）", text: $note)
                }

                if !itemHistory.isEmpty {
                    Section("历史记录 · \(itemHistory.count) 次，可改反应或左滑删除") {
                        ForEach(itemHistory) { exp in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ChineseFormat.dateTime(exp.date))
                                        .font(.subheadline.monospacedDigit())
                                    if let expNote = exp.note, !expNote.isEmpty {
                                        Text(expNote)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                SocialReactionMenu(exposure: exp)
                            }
                        }
                        .onDelete { offsets in
                            let history = itemHistory
                            guard !context.hasChanges || PersistenceHelper.save(context),
                                  let events = try? context.fetch(FetchDescriptor<WalkEventEntity>()) else {
                                saveFailed = true
                                return
                            }
                            for idx in offsets {
                                let exposure = history[idx]
                                if let event = SocialHistory.linkedEvent(for: exposure, among: events) {
                                    context.delete(event)
                                }
                                context.delete(exposure)
                            }
                            guard PersistenceHelper.save(context) else {
                                context.rollback()
                                saveFailed = true
                                return
                            }
                            session.afterDataChanged(context: context)
                        }
                    }
                }
            }
            .navigationTitle("记录社会化体验")
            .navigationBarTitleDisplayMode(.inline)
            .alert("未能保存，请重试", isPresented: $saveFailed) {
                Button("知道了", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("新增一次") {
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        let exposure = SocialExposureEntity(
                            dogID: dog.id,
                            itemID: item.id,
                            date: .now,
                            reaction: reaction,
                            walkID: session.isRecording ? session.activeWalkID : nil,
                            note: trimmed.isEmpty ? nil : trimmed
                        )
                        context.insert(exposure)
                        guard PersistenceHelper.save(context) else {
                            context.delete(exposure)
                            saveFailed = true
                            return
                        }
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
