import Charts
import DogWalkCore
import PhotosUI
import SwiftData
import SwiftUI

struct DogsHubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WeightEntryEntity.date) private var allWeights: [WeightEntryEntity]
    @Query(sort: \SocialItemEntity.sortOrder) private var socialItems: [SocialItemEntity]
    @Query(sort: \SocialExposureEntity.date, order: .reverse) private var allExposures: [SocialExposureEntity]

    @State private var showAddDogSheet = false
    @State private var editingDog: DogEntity?
    @State private var showAddWeightSheet = false
    @State private var showVetSummarySheet = false
    @State private var weightToDelete: WeightEntryEntity?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var activeDog: DogEntity? {
        dogs.first { $0.id == settings.selectedDogID } ?? dogs.first
    }

    private var dogWeights: [WeightEntryEntity] {
        guard let dogID = activeDog?.id else { return [] }
        return allWeights.filter { $0.dogID == dogID }
    }

    private var dogExposures: [SocialExposureEntity] {
        guard let dogID = activeDog?.id else { return [] }
        return allExposures.filter { $0.dogID == dogID }
    }

    private var completedSocialCount: Int {
        let positiveByItem = Dictionary(grouping: dogExposures.filter { $0.reaction.isPositive }, by: \.itemID)
        return socialItems.filter { (positiveByItem[$0.id]?.count ?? 0) >= 3 }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let dog = activeDog {
                        dogProfileCard(dog)
                        guidanceCard(dog)
                        weightCard(dog)
                        socializationOverviewCard(dog)
                        vetReportCard(dog)
                    } else {
                        VStack(spacing: 14) {
                            ZStack {
                                Circle()
                                    .fill(palette.accent.opacity(0.14))
                                    .frame(width: 68, height: 68)
                                Image(systemName: "pawprint.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(palette.accent)
                            }
                            Text("还没有狗狗档案")
                                .font(.headline)
                                .foregroundStyle(palette.primaryText)
                            Text("添加你的第一只狗狗后，可记录体重曲线、40 项社会化清单、幼犬运动保护与就诊摘要。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)
                            Button {
                                showAddDogSheet = true
                            } label: {
                                Label("添加第一只狗狗", systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 11)
                                    .background(palette.accent, in: Capsule())
                                    .foregroundStyle(palette.onAccent)
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 16)
                        .warmCard(palette)
                    }
                }
                .padding(16)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("狗狗")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddDogSheet = true
                    } label: {
                        Label("添加狗狗", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddDogSheet) {
                DogEditorSheet(dog: nil)
            }
            .sheet(item: $editingDog) { dog in
                DogEditorSheet(dog: dog)
            }
            .sheet(isPresented: $showAddWeightSheet) {
                if let dog = activeDog {
                    AddWeightSheet(dog: dog)
                }
            }
            .sheet(isPresented: $showVetSummarySheet) {
                if let dog = activeDog {
                    VetSummarySheet(dog: dog)
                }
            }
            .confirmationDialog(
                "删除这条体重记录？",
                isPresented: Binding(
                    get: { weightToDelete != nil },
                    set: { if !$0 { weightToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let entry = weightToDelete {
                        context.delete(entry)
                        _ = PersistenceHelper.save(context)
                        session.afterDataChanged(context: context)
                        weightToDelete = nil
                    }
                }
                Button("取消", role: .cancel) { weightToDelete = nil }
            }
        }
    }

    private func dogProfileCard(_ dog: DogEntity) -> some View {
        let age = ExerciseGoalEngine.ageInfo(birthday: dog.birthday)
        return VStack(spacing: 12) {
            if dogs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(dogs) { item in
                            Button {
                                settings.selectedDogID = item.id
                                session.syncDogsCatalogToWatch()
                                session.refreshWidgetSnapshot(context: context)
                            } label: {
                                Text(item.name)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(item.id == dog.id ? palette.accent : palette.innerChip, in: Capsule())
                                    .foregroundStyle(item.id == dog.id ? palette.onAccent : palette.primaryText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 14) {
                DogAvatarCircle(dog: dog, size: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text(dog.name)
                        .font(.title2.bold())
                        .foregroundStyle(palette.primaryText)
                    Text([dog.breed.isEmpty ? nil : dog.breed, age?.displayText, dog.energyLevel.shortName]
                        .compactMap { $0 }
                        .joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    if let birthday = dog.birthday {
                        Text("生日：\(ChineseFormat.fullDate(birthday))")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Spacer()
                Button("编辑") {
                    editingDog = dog
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .warmCard(palette)
    }

    private func guidanceCard(_ dog: DogEntity) -> some View {
        let guide = ExerciseGoalEngine.guidance(for: dog.toDTO())
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("遛狗时长参考", systemImage: "figure.walk.motion")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text(guide.isPuppyProtectionMode ? "幼犬保护" : "成犬目标")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.accent.opacity(0.14), in: Capsule())
                    .foregroundStyle(palette.accent)
            }
            Text(guide.explanation)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 14)
    }

    private func weightCard(_ dog: DogEntity) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("体重记录", systemImage: "scalemass")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if let latest = dogWeights.last {
                    Text(ChineseFormat.weight(latest.kg))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(palette.accent)
                }
                Button {
                    showAddWeightSheet = true
                } label: {
                    Label("记一次", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.medium))
                }
            }

            if dogWeights.count >= 2 {
                Chart(dogWeights) { entry in
                    LineMark(
                        x: .value("日期", entry.date),
                        y: .value("体重", entry.kg)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(palette.accent)

                    AreaMark(
                        x: .value("日期", entry.date),
                        y: .value("体重", entry.kg)
                    )
                    .foregroundStyle(palette.accent.opacity(0.12))

                    PointMark(
                        x: .value("日期", entry.date),
                        y: .value("体重", entry.kg)
                    )
                    .foregroundStyle(palette.accent)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(ChineseFormat.shortMonthDay(d))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let kg = value.as(Double.self) {
                                Text(String(format: "%.1f kg", kg))
                            }
                        }
                    }
                }
                .frame(height: 170)
            } else if let only = dogWeights.first {
                Text("已记录 1 条（\(ChineseFormat.fullDate(only.date)) · \(ChineseFormat.weight(only.kg))），再记一次即可生成生长曲线。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                Text("还没有体重记录，幼犬期每周称一次最直观。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            if !dogWeights.isEmpty {
                Divider().overlay(palette.cardBorder)
                ForEach(dogWeights.reversed().prefix(4)) { entry in
                    HStack {
                        Text(ChineseFormat.fullDate(entry.date))
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        if let note = entry.note, !note.isEmpty {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText.opacity(0.75))
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(ChineseFormat.weight(entry.kg))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(palette.primaryText)
                        Button(role: .destructive) {
                            weightToDelete = entry
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption2)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("删除 \(ChineseFormat.fullDate(entry.date)) 的体重记录")
                    }
                }

                if dogWeights.count > 4 {
                    NavigationLink {
                        AllWeightsHistoryView(dog: dog)
                    } label: {
                        HStack {
                            Text("查看全部 \(dogWeights.count) 条体重记录")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.accent)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .warmCard(palette, padding: 14)
    }

    private func socializationOverviewCard(_ dog: DogEntity) -> some View {
        let stage = ExerciseGoalEngine.socializationStage(birthday: dog.birthday)
        let total = max(1, socialItems.count)
        let validItemIDs = Set(socialItems.map(\.id))
        let pendingCount = dogExposures.filter { $0.reaction == .pending && validItemIDs.contains($0.itemID) }.count
        return NavigationLink {
            SocializationView(dog: dog)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("社会化清单", systemImage: "sparkles")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Text("\(completedSocialCount) / \(total) 项达标")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }

                Text(stage.badgeText)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.12), in: Capsule())
                    .foregroundStyle(.purple)

                ProgressView(value: Double(completedSocialCount) / Double(total))
                    .tint(.purple)

                if pendingCount > 0 {
                    Label("有 \(pendingCount) 次接触待确认，点此补记反应", systemImage: "clock")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.accent)
                } else {
                    Text("点此记录反应。每项累计 3 次平静或好奇就会点亮。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .warmCard(palette, padding: 14)
        }
        .buttonStyle(.plain)
    }

    private func vetReportCard(_ dog: DogEntity) -> some View {
        Button {
            showVetSummarySheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "cross.case.fill")
                    .font(.title3)
                    .foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accent.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("导出兽医就诊摘要（近 14 天）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text("一页汇总近期排便频次、1–7 性状与体重走势，方便换粮观察或去医院沟通。")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            .warmCard(palette, padding: 14)
        }
        .buttonStyle(.plain)
    }
}

struct AllWeightsHistoryView: View {
    let dog: DogEntity

    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session
    @Query(sort: \WeightEntryEntity.date, order: .reverse) private var allWeights: [WeightEntryEntity]

    private var dogWeights: [WeightEntryEntity] {
        allWeights.filter { $0.dogID == dog.id }
    }

    var body: some View {
        List {
            ForEach(dogWeights) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ChineseFormat.fullDate(entry.date))
                            .font(.subheadline)
                        if let note = entry.note, !note.isEmpty {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(ChineseFormat.weight(entry.kg))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
            .onDelete { offsets in
                for idx in offsets {
                    context.delete(dogWeights[idx])
                }
                _ = PersistenceHelper.save(context)
                session.afterDataChanged(context: context)
            }
        }
        .navigationTitle("\(dog.name) 全部体重")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DogEditorSheet: View {
    let dog: DogEntity?
    var suggestedName = ""
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var allDogs: [DogEntity]

    @State private var name = ""
    @State private var breed = ""
    @State private var hasBirthday = false
    @State private var birthday = Date()
    @State private var energyLevel: EnergyLevel = .medium
    @State private var useCustomGoal = false
    @State private var customDailyGoal = 30
    @State private var useCustomPuppyCap = false
    @State private var customPuppyCap = 15
    @State private var avatarItem: PhotosPickerItem?
    @State private var avatarData: Data?
    @State private var showDeleteDogConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("照片与基本信息") {
                    HStack(spacing: 14) {
                        Group {
                            if let avatarData, let ui = UIImage(data: avatarData) {
                                Image(uiImage: ui).resizable().scaledToFill()
                            } else {
                                ZStack {
                                    Color.accentColor.opacity(0.14)
                                    Image(systemName: "pawprint.fill").font(.title).foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .frame(width: 60, height: 60)
                        .clipShape(Circle())

                        PhotosPicker(selection: $avatarItem, matching: .images, photoLibrary: .shared()) {
                            Text("选择狗狗真实照片作头像")
                        }
                    }
                    TextField("名字（如：豆包、可乐）", text: $name)
                    TextField("品种（如：柯基、柴犬、边牧）", text: $breed)
                    Toggle("记录生日（用于自动计算幼犬保护与窗口期）", isOn: $hasBirthday)
                    if hasBirthday {
                        DatePicker("生日", selection: $birthday, in: ...Date(), displayedComponents: .date)
                    }
                }
                Section("运动量参考") {
                    Picker("品种能量等级", selection: $energyLevel) {
                        ForEach(EnergyLevel.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    Toggle("自定义每日目标时长", isOn: $useCustomGoal)
                    if useCustomGoal {
                        Stepper("每日目标：\(customDailyGoal) 分钟", value: $customDailyGoal, in: 10...240, step: 5)
                    }
                    Toggle("自定义单次遛狗上限（幼犬/伤愈保护）", isOn: $useCustomPuppyCap)
                    if useCustomPuppyCap {
                        Stepper("单次上限：\(customPuppyCap) 分钟", value: $customPuppyCap, in: 5...60, step: 5)
                    }
                }

                if dog != nil {
                    Section {
                        Button("删除狗狗档案", role: .destructive) {
                            showDeleteDogConfirm = true
                        }
                    } footer: {
                        Text("删除档案会清除体重和社会化打卡。散步和排泄记录会保留在全部历史中。")
                    }
                }
            }
            .navigationTitle(dog == nil ? "添加狗狗" : "编辑档案")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let dog {
                    name = dog.name
                    breed = dog.breed
                    hasBirthday = dog.birthday != nil
                    birthday = dog.birthday ?? Date()
                    energyLevel = dog.energyLevel
                    avatarData = dog.avatarData
                    if let g = dog.customDailyGoalMinutes {
                        useCustomGoal = true
                        customDailyGoal = g
                    }
                    if let cap = dog.customPuppyCapMinutes {
                        useCustomPuppyCap = true
                        customPuppyCap = cap
                    }
                } else if name.isEmpty {
                    name = suggestedName
                }
            }
            .alert("档案保存失败，请检查储存空间后重试。", isPresented: $saveFailed) {
                Button("知道了", role: .cancel) {}
            }
            .task(id: avatarItem) {
                guard let item = avatarItem else { return }
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let compressed = await Task.detached(priority: .userInitiated) {
                        ImageDownsampler.downsampleJPEG(data: raw, maxPixelSize: 512, quality: 0.80)
                    }.value
                    if !Task.isCancelled, let compressed {
                        avatarData = compressed
                    }
                }
            }
            .confirmationDialog("确定删除「\(dog?.name ?? "狗狗")」的档案？", isPresented: $showDeleteDogConfirm, titleVisibility: .visible) {
                Button("删除档案", role: .destructive) {
                    if let dog {
                        deleteDog(dog)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("体重和社会化打卡将被清除。已保留的散步和排泄记录不会转给其它狗狗。")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalName = trimmed.isEmpty ? "小狗" : trimmed
                        let trimmedBreed = breed.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let dog {
                            let prevName = dog.name
                            let prevBreed = dog.breed
                            let prevBirthday = dog.birthday
                            let prevEnergy = dog.energyLevelRaw
                            let prevGoal = dog.customDailyGoalMinutes
                            let prevCap = dog.customPuppyCapMinutes
                            let prevAvatar = dog.avatarData
                            dog.name = finalName
                            dog.breed = trimmedBreed
                            dog.birthday = hasBirthday ? birthday : nil
                            dog.energyLevel = energyLevel
                            dog.customDailyGoalMinutes = useCustomGoal ? customDailyGoal : nil
                            dog.customPuppyCapMinutes = useCustomPuppyCap ? customPuppyCap : nil
                            dog.avatarData = avatarData
                            guard PersistenceHelper.save(context) else {
                                dog.name = prevName
                                dog.breed = prevBreed
                                dog.birthday = prevBirthday
                                dog.energyLevelRaw = prevEnergy
                                dog.customDailyGoalMinutes = prevGoal
                                dog.customPuppyCapMinutes = prevCap
                                dog.avatarData = prevAvatar
                                saveFailed = true
                                return
                            }
                        } else {
                            let newDog = DogEntity(
                                name: finalName,
                                breed: trimmedBreed,
                                birthday: hasBirthday ? birthday : nil,
                                energyLevel: energyLevel,
                                customDailyGoalMinutes: useCustomGoal ? customDailyGoal : nil,
                                customPuppyCapMinutes: useCustomPuppyCap ? customPuppyCap : nil,
                                avatarData: avatarData
                            )
                            context.insert(newDog)
                            guard PersistenceHelper.save(context) else {
                                context.delete(newDog)
                                saveFailed = true
                                return
                            }
                            settings.selectedDogID = newDog.id
                        }
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func deleteDog(_ target: DogEntity) {
        let targetID = target.id
        let changes = ModelContext(context.container)
        changes.autosaveEnabled = false
        guard let dogs = try? changes.fetch(FetchDescriptor<DogEntity>()),
              let current = dogs.first(where: { $0.id == targetID }),
              let weights = try? changes.fetch(FetchDescriptor<WeightEntryEntity>()),
              let exposures = try? changes.fetch(FetchDescriptor<SocialExposureEntity>()) else {
            saveFailed = true
            return
        }
        for weight in weights where weight.dogID == targetID { changes.delete(weight) }
        for exposure in exposures where exposure.dogID == targetID { changes.delete(exposure) }
        // 轨迹和打点保留原档案 ID，避免和未建档记录混在一起，也不会误归给另一只狗。
        let remaining = allDogs.first { $0.id != targetID }
        changes.delete(current)
        guard PersistenceHelper.save(changes) else {
            saveFailed = true
            return
        }
        if settings.selectedDogID == targetID {
            settings.selectedDogID = remaining?.id
        }
        session.afterDataChanged(context: context)
        dismiss()
    }
}

struct AddWeightSheet: View {
    let dog: DogEntity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @State private var date = Date()
    @State private var kgText = ""
    @State private var note = ""

    private var parsedKg: Double? {
        let normalized = kgText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(normalized), v.isFinite, v >= 0.1, v <= 150 else { return nil }
        return v
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("记录 \(dog.name) 体重") {
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    HStack {
                        Text("体重（kg）")
                        Spacer()
                        TextField("例如 4.2", text: $kgText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 110)
                    }
                    TextField("备注（可选，如：驱虫前称重）", text: $note)
                }
            }
            .navigationTitle("记录体重")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let kg = parsedKg else { return }
                        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        context.insert(WeightEntryEntity(dogID: dog.id, date: date, kg: kg, note: trimmedNote.isEmpty ? nil : trimmedNote))
                        _ = PersistenceHelper.save(context)
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(parsedKg == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
