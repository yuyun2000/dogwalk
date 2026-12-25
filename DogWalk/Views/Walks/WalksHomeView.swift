import Charts
import DogWalkCore
import SwiftData
import SwiftUI

private struct HomeLayoutRow: Identifiable {
    let id: String
    let modules: [PhoneHomeModuleConfig]
}

struct WalksHomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showProgress = false
    @State private var showWeek = false
    @Binding var showActiveWalkSheet: Bool
    var onSwitchTab: (AppTabKind) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session
    @Environment(WeatherService.self) private var weather

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkEntity.startDate, order: .reverse) private var walks: [WalkEntity]
    @Query private var healthLinks: [LocalHealthLinkEntity]
    @Query(sort: \LocalHealthWalkEntity.startDate, order: .reverse) private var localHealthWalks: [LocalHealthWalkEntity]
    @Query(sort: \WalkEventEntity.timestamp, order: .reverse) private var allEvents: [WalkEventEntity]
    @Query(sort: \WeightEntryEntity.date) private var allWeights: [WeightEntryEntity]
    @Query(sort: \SocialItemEntity.sortOrder) private var socialItems: [SocialItemEntity]
    @Query(sort: \SocialExposureEntity.date, order: .reverse) private var allExposures: [SocialExposureEntity]

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pageWidth: CGFloat = 0
    @State private var secondaryPage: HomeNavigation.Page?
    #if DEBUG
    @State private var showDemoShare = false
    @State private var showDemoCollar = false
    #endif
    @State private var firstDogName = ""
    @State private var showPoopPickerSheet = false
    @State private var showManualWalkSheet = false
    @State private var showAddDogSheet = false
    @State private var navigateToStats = false
    @State private var navigateToTheme = false
    @State private var standaloneEventToDelete: WalkEventEntity?
    @State private var hasWeatherCoord = false
    @State private var cachedWeeklyReport: WalkAnalyticsReport = WalkAnalyticsEngine.buildReport(
        walks: [],
        events: [],
        dogID: nil,
        period: .week
    )

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var simpleHome: Bool {
        !settings.showFullHome && settings.uiLayout.supportsSimpleHome
    }

    private var activeDog: DogEntity? {
        if session.isRecording, let id = session.activeDogIDs.first { return dogs.first { $0.id == id } }
        return dogs.first { $0.id == settings.selectedDogID } ?? dogs.first
    }

    private func matchesActiveDog(_ walk: WalkEntity) -> Bool {
        DogRecordScope(activeDog?.id).includes(walkDogIDs: walk.dogIDs)
    }

    private func matchesActiveDog(_ event: WalkEventEntity) -> Bool {
        DogRecordScope(activeDog?.id).includes(eventDogID: event.dogID)
    }

    private var guidance: ExerciseGuidance? {
        activeDog.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }
    }

    private var todayWalks: [WalkEntity] {
        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        return walks.filter { $0.startDate >= startOfDay && matchesActiveDog($0) }
    }

    private var todayLocalHealthWalks: [LocalHealthWalkEntity] {
        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        return localHealthWalks.filter { $0.startDate >= startOfDay && DogRecordScope(activeDog?.id).includes(walkDogIDs: $0.dogIDs) }
    }

    private var todayWalkCount: Int {
        todayWalks.count + todayLocalHealthWalks.count
    }

    private var todayActiveMinutes: Int {
        (todayWalks.reduce(0) { $0 + $1.activeSeconds } + todayLocalHealthWalks.reduce(0) { $0 + $1.activeSeconds }) / 60
    }

    private var todayStandaloneEvents: [WalkEventEntity] {
        let startOfDay = ChineseFormat.calendar.startOfDay(for: .now)
        return allEvents.filter { $0.walkID == nil && $0.timestamp >= startOfDay && matchesActiveDog($0) }
    }

    private var lastPoop: WalkEventEntity? {
        allEvents.first { $0.type == .poop && matchesActiveDog($0) }
    }

    private var lastPee: WalkEventEntity? {
        allEvents.first { $0.type == .pee && matchesActiveDog($0) }
    }

    private var eventsByWalkID: [UUID: [WalkEventEntity]] {
        Dictionary(grouping: allEvents.filter { $0.walkID != nil }, by: { $0.walkID! })
    }

    private var customCardsByID: [String: AgentCustomCardSpec] {
        Dictionary((settings.uiLayout.customCards ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// 将启用模块按 `columnSpan` 打包为单列行与双列并排行（相邻两个 `columnSpan == 1` 自动横向并排）。
    private var packedLayoutRows: [HomeLayoutRow] {
        let visible = settings.uiLayout.phoneHomeModules.filter(isModuleCurrentlyVisible)
        return HomeNavigation.packedRows(
            visible, simpleHome: simpleHome, allowsTwoColumns: pageWidth >= 350 && typeSize < .xxLarge
        ).map { modules in
            HomeLayoutRow(id: modules.map(\.id).joined(separator: "+"), modules: modules)
        }
    }

    private func isModuleCurrentlyVisible(_ mod: PhoneHomeModuleConfig) -> Bool {
        guard mod.enabled else { return false }
        switch mod.kind {
        case .weeklyOverviewMini:
            return !simpleHome || cachedWeeklyReport.totalWalks > 0
        case .recentWalks:
            return !simpleHome || !walks.isEmpty || !localHealthWalks.isEmpty
        case .weatherPawTip:
            return settings.weatherTipEnabled && (!simpleHome || hasWeatherCoord)
        case .agentBriefing:
            return settings.uiLayout.agentBriefing != nil
        case .standalonePotty:
            return !todayStandaloneEvents.isEmpty
        case .customCard:
            guard let cid = mod.customCardID else { return false }
            return customCardsByID[cid] != nil
        default:
            return true
        }
    }

    private var navigation: HomeNavigation { HomeNavigation(layout: settings.uiLayout) }

    private func openPage(_ tab: AppTabKind) {
        switch navigation.destination(for: tab) {
        case .tab(let item): onSwitchTab(item)
        case .push(let page): secondaryPage = page
        }
    }

    @State private var discardReview: UUID?
    @AppStorage("energyUpgradeSeen.v1") private var energyUpgradeSeen = false

    @ViewBuilder private var watchInbox: some View {
        if !energyUpgradeSeen, !session.isRecording, settings.hkWriteMode != .localOnly,
           !DogWalkModelContainer.isStoreDemoMode, HealthKitManager.shared.needsEnergyUpgrade {
            VStack(alignment: .leading, spacing: 8) {
                Text("让新训练显示动态千卡").font(.headline)
                Text("允许读写动态能量后，可把手表采集到的千卡关联到新训练。也可以稍后在设置中授权。").font(.subheadline)
                HStack {
                    Button("检查健康授权") {
                        Task { if await HealthKitManager.shared.requestAuthorization() { energyUpgradeSeen = true } }
                    }
                    Spacer()
                    Button("稍后") { energyUpgradeSeen = true }
                }
            }.warmCard(palette)
        }
        ForEach(session.pendingWatchReviews.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
            if let date = session.pendingWatchReviews[id] {
                VStack(alignment: .leading, spacing: 8) {
                    Text("手表记录待核对").font(.headline)
                    Text("\(ChineseFormat.dateTime(date)) 与已有散步时间重叠，暂未计入统计。")
                    Button("是不同的两趟，分别保存") { session.resolveWatchReview(id, keepBoth: true) }
                    Button("只留原记录…") { discardReview = id }
                }.warmCard(palette)
            }
        }
        .confirmationDialog("丢弃这份待核对的手表记录及其中的打点？", isPresented: Binding(
            get: { discardReview != nil }, set: { if !$0 { discardReview = nil } }
        ), titleVisibility: .visible, presenting: discardReview) { id in
            Button("丢弃手表副本", role: .destructive) { session.resolveWatchReview(id, keepBoth: false) }
        }
        ForEach(walks.filter { $0.source == .watch && $0.dogIDs.isEmpty }) { walk in
            VStack(alignment: .leading, spacing: 8) {
                Text("手表散步待认领 · \(ChineseFormat.dateTime(walk.startDate))").font(.headline)
                if dogs.isEmpty {
                    Text("先在狗狗页添加档案，再回来认领。")
                } else {
                    Menu("为这趟散步和打点选择狗狗") {
                        ForEach(dogs) { dog in
                            Button(dog.name) {
                                do {
                                    let writer = ModelContext(context.container)
                                    writer.autosaveEnabled = false
                                    guard let record = writer.model(for: walk.persistentModelID) as? WalkEntity,
                                          let owner = writer.model(for: dog.persistentModelID) as? DogEntity else { return }
                                    try WatchAssignment.assign(record, to: owner, in: writer)
                                    session.afterDataChanged(context: context)
                                } catch { session.statusBanner = "认领失败，请重试。" }
                            }
                        }
                    }
                }
            }.warmCard(palette)
        }
    }

    private var reportRefreshKey: String {
        let latestWalk = walks.first?.updatedAt.timeIntervalSince1970 ?? 0
        let latestLocal = localHealthWalks.first?.updatedAt.timeIntervalSince1970 ?? 0
        let latestEvent = allEvents.first?.id.uuidString ?? "none"
        return "\(walks.count)-\(latestWalk)-\(localHealthWalks.count)-\(latestLocal)-\(allEvents.count)-\(latestEvent)-\(activeDog?.id.uuidString ?? "none")-\(dogs.count)"
    }

    private var weatherRefreshKey: String {
        "\(settings.weatherTipEnabled)-\(settings.homeLatitude ?? 999)-\(settings.homeLongitude ?? 999)-\(settings.homeLabel)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: palette.sectionSpacing) {
                    if let banner = session.statusBanner ?? session.lastWatchSyncMessage {
                        statusBannerView(banner)
                    }

                    watchInbox
                    // 声明式 SDUI 布局引擎：支持用户与 Agent 决定元素、子元素、顺序、双列并排与自定义卡片
                    ForEach(packedLayoutRows) { row in
                        if row.modules.count == 2 {
                            HStack(alignment: .top, spacing: 10) {
                                renderModule(row.modules[0])
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
                                renderModule(row.modules[1])
                                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
                            }
                        } else if let only = row.modules.first {
                            renderModule(only)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .dogWalkCanvas(palette)
            .navigationDestination(item: $secondaryPage) { page in
                switch page {
                case .footprints: FootprintsAndTripsView(embedded: true)
                case .dogs: DogsHubView(embedded: true)
                }
            }
            .navigationTitle(settings.uiLayout.phoneChrome?.homeTitle ?? "带狗去")
            .navigationDestination(isPresented: $navigateToStats) {
                WalkStatsView()
            }
            .navigationDestination(isPresented: $navigateToTheme) {
                ThemeAndLayoutSettingsView()
            }
            #if DEBUG
            .navigationDestination(isPresented: $showDemoCollar) {
                if let demo = walks.first(where: { $0.dogActivity?.gaitSamples != nil }) {
                    WalkDetailView(walk: demo)
                }
            }
            .sheet(isPresented: $showDemoShare) {
                if let walk = walks.first(where: { $0.routePoints.count > 1 }) {
                    WalkShareCardSheet(walk: walk, events: eventsByWalkID[walk.id] ?? [], dogs: dogs)
                }
            }
            .task {
                if DogWalkModelContainer.isStoreDemoMode, let target = StoreDemoFixtureLoader.requestedScreen {
                    try? await Task.sleep(for: .milliseconds(500))
                    switch target {
                    case "shareCard": showDemoShare = true
                    case "collarDetail": showDemoCollar = true
                    case "openDogs": performAgentAction(.openDogs)
                    case "openFootprints": performAgentAction(.openFootprints)
                    case "stats":
                        navigateToStats = true
                    case "themeDesigner", "themeImport":
                        navigateToTheme = true
                    case "activeWalk":
                        showActiveWalkSheet = true
                    default:
                        break
                    }
                }
            }
            #endif
            .toolbar { homeToolbar }
            .sheet(isPresented: $showPoopPickerSheet) {
                QuickPoopSheet { score, note in
                    _ = session.logQuickEvent(type: .poop, stoolScore: score, dogID: activeDog?.id, note: note, firstDogName: firstDogName)
                }
            }
            .sheet(isPresented: $showManualWalkSheet) {
                ManualWalkEntrySheet(defaultDogID: activeDog?.id, firstDogName: firstDogName)
            }
            .sheet(isPresented: $showAddDogSheet) {
                DogEditorSheet(dog: nil, suggestedName: firstDogName)
            }
            .confirmationDialog(
                "删除这条在家记录？",
                isPresented: Binding(
                    get: { standaloneEventToDelete != nil },
                    set: { if !$0 { standaloneEventToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let ev = standaloneEventToDelete {
                        context.delete(ev)
                        _ = PersistenceHelper.save(context)
                        session.afterDataChanged(context: context)
                        standaloneEventToDelete = nil
                    }
                }
                Button("取消", role: .cancel) {
                    standaloneEventToDelete = nil
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: activeDog?.id) { _, _ in
                firstDogName = ""
            }
            .task(id: reportRefreshKey) {
                if settings.selectedDogID == nil, let first = dogs.first {
                    settings.selectedDogID = first.id
                }
                cachedWeeklyReport = WalkAnalyticsEngine.buildReport(
                    walks: walks.map { $0.toSummaryDTO() } + localHealthWalks.map { $0.toSummaryDTO() },
                    events: allEvents.map { $0.toDTO() },
                    dogID: activeDog?.id,
                    period: .week
                )
            }
            .task(id: weatherRefreshKey) {
                let coord = settings.homeCoordinate
                    ?? session.latestLocation.map { GeoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
                hasWeatherCoord = (coord != nil)
                await weather.refreshIfNeeded(
                    coordinate: coord,
                    label: settings.homeLabel.isEmpty ? nil : settings.homeLabel
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var homeToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if session.isRecording {
                Label(session.activeDogName, systemImage: "pawprint.fill").font(.subheadline)
            } else if dogs.count > 1 {
                Menu {
                    ForEach(dogs) { dog in
                        Button {
                            settings.selectedDogID = dog.id
                            session.syncDogsCatalogToWatch()
                            session.refreshWidgetSnapshot(context: context)
                        } label: {
                            if dog.id == activeDog?.id {
                                Label(dog.name, systemImage: "checkmark")
                            } else {
                                Text(dog.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(activeDog?.name ?? "狗狗")
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                }
                .accessibilityLabel("切换当前狗狗，当前为\(activeDog?.name ?? "未选择")")
            }
        }
        if settings.uiLayout.supportsSimpleHome || !navigation.moreActions.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(navigation.moreActions) { act in
                        Button(act.defaultTitle, systemImage: act.defaultSymbol) { performAgentAction(act) }
                    }
                    if settings.uiLayout.supportsSimpleHome {
                        Divider()
                        Toggle("完整首页", isOn: Binding(
                            get: { settings.showFullHome },
                            set: { settings.showFullHome = $0 }
                        ))
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: - 安全动作调度（供工具栏、自定义快捷区与 Agent 自定义卡片按钮共用）

    private func performAgentAction(_ action: AgentAppActionKind) {
        switch action {
        case .startWalk:
            if session.isRecording {
                showActiveWalkSheet = true
            } else {
                let dog = activeDog
                session.startPhoneWalk(
                    dogIDs: dog.map { [$0.id] } ?? [],
                    dogName: dog?.name ?? "狗狗",
                    puppyCapMinutes: guidance?.singleWalkCapMinutes,
                    presentSheet: true,
                    firstDogName: firstDogName
                )
                showActiveWalkSheet = session.isRecording
            }
        case .logPee:
            session.logQuickEvent(type: .pee, dogID: activeDog?.id, firstDogName: firstDogName)
        case .logPoop:
            showPoopPickerSheet = true
        case .logWater:
            session.logQuickEvent(type: .note, dogID: activeDog?.id, note: "喝水", firstDogName: firstDogName)
        case .openStats:
            navigateToStats = true
        case .openThemeSettings:
            navigateToTheme = true
        case .openManualWalk:
            showManualWalkSheet = true
        case .openFootprints:
            openPage(.footprints)
        case .openDogs:
            openPage(.dogs)
        case .openSettings:
            openPage(.settings)
        }
    }

    // MARK: - 声明式模块渲染分发

    @ViewBuilder
    private func renderModule(_ config: PhoneHomeModuleConfig) -> some View {
        switch config.kind {
        case .greetingHeader:
            greetingBanner(config)
        case .weatherPawTip:
            weatherPawTipCard(config)
        case .agentBriefing:
            if let briefing = settings.uiLayout.agentBriefing {
                agentBriefingCard(briefing, config: config)
            }
        case .todayProgressHero:
            todaySummaryCard(config)
        case .quickActions:
            primaryActionSection(config)
        case .standalonePotty:
            standalonePottyCard(config)
        case .weeklyOverviewMini:
            weeklyMiniCard(config)
        case .dogProfileMini:
            dogProfileMiniCard(config)
        case .footprintsMini:
            footprintsMiniCard(config)
        case .recentWalks:
            recentWalksSection(config)
        case .customCard:
            if let cid = config.customCardID, let card = customCardsByID[cid] {
                agentCustomCardView(card, config: config)
            }
        }
    }

    // MARK: - 1. 温馨时段问候

    private func greetingBanner(_ config: PhoneHomeModuleConfig) -> some View {
        let headline: String
        let subtitle: String
        if let dog = activeDog {
            let auto = DogWalkThemePalette.defaultGreeting(dogName: dog.name)
            headline = config.customTitle ?? auto.headline
            subtitle = settings.uiLayout.customGreeting ?? auto.subtitle
        } else {
            headline = config.customTitle ?? "欢迎来到带狗去"
            subtitle = settings.uiLayout.customGreeting ?? "记录每一次散步轨迹、排泄与旅行日记"
        }
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if !config.isElementHidden("headline") {
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
                if !config.isElementHidden("subtitle") {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, config.shape == nil ? 0 : 10)
        .padding(.horizontal, config.shape == nil ? 0 : 14)
        .background {
            if let shape = config.shape {
                PhoneModuleOutline(shape: shape, fallbackRadius: palette.cardRadius).fill(palette.card)
            }
        }
    }

    // MARK: - 2. Apple 天气与地面防烫爪 / 防冻爪微提示（精简单行署名）

    private func weatherPawTipCard(_ config: PhoneHomeModuleConfig) -> some View {
        Group {
            if let advice = weather.advice {
                let tint = pawRiskColor(advice.level)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: weather.snapshot?.symbolName ?? advice.level.systemImage)
                            .symbolRenderingMode(.hierarchical)
                            .font(.title3)
                            .foregroundStyle(tint)
                            .frame(width: 34, height: 34)
                            .background(tint.opacity(0.14), in: Circle())

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(advice.level.badgeTitle)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(tint.opacity(0.15), in: Capsule())
                                    .foregroundStyle(tint)
                                Text(advice.headline)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(config.columnSpan == 1 ? 2 : 1)
                                    .minimumScaleFactor(0.85)
                            }
                            if !config.isElementHidden("detail") {
                                Text(advice.detail)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    // 精简一行官方署名（ Weather 链接直达数据源声明页，不再铺满整屏）
                    HStack(spacing: 8) {
                        if let snap = weather.snapshot {
                            Text("更新于 \(ChineseFormat.timeOnly(snap.fetchedAt))")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText.opacity(0.75))
                        }
                        Spacer()
                        if let legalURL = weather.attributionLegalURL {
                            Link(destination: legalURL) {
                                let mark = palette.isDarkCanvas ? weather.attributionMarkLightURL : weather.attributionMarkDarkURL
                                AsyncImage(url: mark) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFit().frame(height: 14)
                                    } else {
                                        Text(weather.attributionText)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(palette.primaryText)
                                    }
                                }
                            }
                            .accessibilityLabel("Apple 天气与其他数据来源")
                        }
                    }
                }
                .warmCard(palette, padding: 13, shape: config.shape)
            } else if settings.homeCoordinate == nil && !hasWeatherCoord {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max")
                        .foregroundStyle(palette.secondaryAccent)
                    Text("在「设置 → 常住地」标一下家的位置，首页会自动显示 Apple 天气与地面护爪提示。")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                }
                .warmCard(palette, padding: 12, shape: config.shape)
            } else if let err = weather.lastError {
                HStack(spacing: 10) {
                    Image(systemName: "cloud.slash")
                        .foregroundStyle(palette.secondaryText)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                }
                .warmCard(palette, padding: 12, shape: config.shape)
            }
        }
    }

    private func pawRiskColor(_ level: PawHeatRiskLevel) -> Color {
        switch level {
        case .hotDanger: .red
        case .warmCaution: .orange
        case .rainy: .blue
        case .freezingSnow: .cyan
        case .cool: .teal
        case .comfortable: palette.accent
        }
    }

    // MARK: - 3. Agent 每日贴士卡

    private func agentBriefingCard(_ briefing: AgentBriefingCardData, config: PhoneHomeModuleConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.bold())
                    .foregroundStyle(palette.secondaryAccent)
                Text(briefing.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                if let badge = briefing.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.secondaryAccent.opacity(0.15), in: Capsule())
                        .foregroundStyle(palette.secondaryAccent)
                }
                Spacer()
                Button {
                    settings.uiLayout.agentBriefing = nil
                    settings.uiLayout.updatedAt = .now
                    AgentExportService.shared.scheduleSync(context: context, settings: settings)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭 Agent 贴士卡")
            }
            Text(briefing.message)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text("来自 \(briefing.updatedBy) · \(ChineseFormat.dateTime(briefing.updatedAt))")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText.opacity(0.75))
        }
        .warmCard(palette, padding: 14, shape: config.shape)
        .overlay(
            PhoneModuleOutline(shape: config.shape, fallbackRadius: palette.cardRadius)
                .stroke(palette.secondaryAccent.opacity(0.35), lineWidth: 1.2)
        )
    }

    // MARK: - 4. 今日遛狗温馨圆环主卡

    @ViewBuilder
    private func todaySummaryCard(_ config: PhoneHomeModuleConfig) -> some View {
        if let dog = activeDog {
            if config.styleVariant == "hero" || config.styleVariant == "minimal" ||
                config.columnSpan == 1 || typeSize >= .xxLarge {
                verticalProgress(dog, config: config)
            } else {
                dogProgressHeroCard(dog, config: config)
            }
        } else {
            firstDogOnboardingCard(config)
        }
    }

    private func firstDogOnboardingCard(_ config: PhoneHomeModuleConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("今天和谁出门？", systemImage: "pawprint.fill")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
            TextField("狗狗的名字（选填）", text: $firstDogName)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .onChange(of: firstDogName) { _, value in
                    if value.count > 32 { firstDogName = String(value.prefix(32)) }
                }
            Text("第一次记录时会自动建档。留空就叫「我的狗狗」，以后可以改名、补生日。")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showAddDogSheet = true
            } label: {
                Label("先填写完整档案", systemImage: "chevron.right")
                    .font(.subheadline)
                    .foregroundStyle(palette.accent)
            }
            .buttonStyle(.plain)
        }
        .warmCard(palette, shape: config.shape)
    }

    private func verticalProgress(_ dog: DogEntity, config: PhoneHomeModuleConfig) -> some View {
        let hero = config.styleVariant == "hero"
        let minimal = config.styleVariant == "minimal"
        let goal = max(1, guidance?.dailyGoalMinutes ?? 60)
        let minutes = todayActiveMinutes
        let tight = config.columnSpan == 1 || typeSize >= .xxLarge
        return VStack(alignment: .leading, spacing: hero ? 14 : 9) {
            HStack(spacing: 7) {
                if !minimal && !config.isElementHidden("avatar") {
                    DogAvatarCircle(dog: dog, size: hero ? 36 : 25)
                }
                Text(config.customTitle ?? dog.name).font(.headline)
                Spacer(minLength: 0)
                if !config.isElementHidden("walkCount") {
                    Text("\(todayWalkCount) 次").font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .foregroundStyle(palette.primaryText)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(minutes)")
                    .walkNumber(minutes)
                    .font(hero ? .largeTitle.bold() : .title2.bold())
                    .foregroundStyle(palette.accent)
                Text("/ \(goal) 分钟").font(.subheadline).foregroundStyle(palette.secondaryText)
            }
            .monospacedDigit()
            if !config.isElementHidden("ringGauge") {
                let fraction = showProgress || reduceMotion ? min(1, Double(minutes) / Double(goal)) : 0
                ProgressView(value: fraction)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.55), value: fraction)
                    .onAppear { showProgress = true }
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
                    .accessibilityLabel("今日遛狗进度")
            }
            if guidance?.isPuppyProtectionMode == true {
                Text("幼犬保护 · 单次上限 \(guidance?.singleWalkCapMinutes ?? 10) 分钟")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            }
            if !minimal && !tight {
                HStack {
                    if !config.isElementHidden("ageBadge"), let age = guidance?.age {
                        Text(age.displayText).font(.caption).foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    if !config.isElementHidden("watchBadge") { watchStatusBadge }
                }
                if !config.isElementHidden("pottyPills") && (lastPoop != nil || lastPee != nil) {
                    pottyPills
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: minimal ? 12 : nil, shape: config.shape)
    }

    private func dogProgressHeroCard(_ dog: DogEntity, config: PhoneHomeModuleConfig) -> some View {
        let goal = max(1, guidance?.dailyGoalMinutes ?? 60)
        let progress = min(1.0, Double(todayActiveMinutes) / Double(goal))
        let isCompact = simpleHome || config.styleVariant == "compact"

        return VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            HStack(alignment: .center, spacing: 14) {
                if !config.isElementHidden("ringGauge") {
                    WarmRingGauge(
                        progress: progress,
                        primaryValue: "\(todayActiveMinutes)",
                        unitLabel: "/ \(goal) 分",
                        accent: palette.accent,
                        secondaryAccent: palette.secondaryAccent,
                        trackColor: palette.innerChip,
                        size: isCompact ? 76 : 92
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if !config.isElementHidden("avatar") {
                            DogAvatarCircle(dog: dog, size: 30)
                        }
                        Text(config.customTitle ?? dog.name)
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        if !config.isElementHidden("ageBadge"), let age = guidance?.age {
                            Text(age.displayText)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(palette.accent.opacity(0.14), in: Capsule())
                                .foregroundStyle(palette.accent)
                        }
                        Spacer(minLength: 0)
                    }

                    Text(guidance?.isPuppyProtectionMode == true
                         ? "幼犬保护 · 单次上限 \(guidance?.singleWalkCapMinutes ?? 10) 分钟"
                         : "每日建议遛狗时长 \(goal) 分钟")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    HStack(spacing: 8) {
                        if !config.isElementHidden("walkCount") {
                            Text("今日 \(todayWalkCount) 次 · \(todayActiveMinutes) 分钟")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                        }
                        if !simpleHome && !config.isElementHidden("watchBadge") {
                            watchStatusBadge
                        }
                    }
                }
            }

            if !config.isElementHidden("pottyPills") && (!simpleHome || lastPoop != nil || lastPee != nil) {
                Divider().overlay(palette.cardBorder)

                pottyPills
            }
        }
        .warmCard(palette, shape: config.shape)
    }

    private var pottyPills: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            HStack(spacing: 10) {
                pottyStatusPill(
                    title: "上次便便",
                    value: lastPoop.map { ChineseFormat.elapsedSince($0.timestamp, reference: timeline.date) } ?? "暂无记录",
                    subtitle: lastPoop?.stoolScore.flatMap { StoolScoreInfo.info(for: $0)?.label },
                    icon: "leaf.fill",
                    tint: .brown
                )
                pottyStatusPill(
                    title: "上次尿尿",
                    value: lastPee.map { ChineseFormat.elapsedSince($0.timestamp, reference: timeline.date) } ?? "暂无记录",
                    subtitle: lastPee.map { ChineseFormat.timeOnly($0.timestamp) },
                    icon: "drop.fill",
                    tint: .blue
                )
            }
        }
    }

    private var watchStatusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(session.isWatchReachable ? Color.green : (session.isWatchPaired ? Color.orange : palette.secondaryText.opacity(0.45)))
                .frame(width: 6, height: 6)
            Text(session.isWatchReachable ? "Watch 已连" : (session.isWatchPaired ? "Watch 配对" : "手机模式"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(palette.innerChip, in: Capsule())
    }

    private func pottyStatusPill(title: String, value: String, subtitle: String?, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.13), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(palette.innerChip, in: RoundedRectangle(cornerRadius: max(10, palette.cardRadius - 8), style: .continuous))
    }

    // MARK: - 5. 主按钮与随手记（支持 Agent 自定义按钮编排）

    private func primaryActionSection(_ config: PhoneHomeModuleConfig) -> some View {
        HomeActions(
            config: config,
            buttons: settings.uiLayout.phoneChrome?.quickActionButtons,
            palette: palette,
            dogName: activeDog?.name,
            recording: session.isRecording,
            perform: performAgentAction
        )
    }

    // MARK: - 6. 居家记录

    private func standalonePottyCard(_ config: PhoneHomeModuleConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(config.customTitle ?? "今日在家 / 阳台记录（\(todayStandaloneEvents.count)）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            ForEach(todayStandaloneEvents.prefix(config.maxItems ?? .max)) { ev in
                HStack(spacing: 10) {
                    Image(systemName: ev.type.systemImage)
                        .foregroundStyle(ev.type == .pee ? .blue : .brown)
                        .frame(width: 24)
                    Text(ev.type.displayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    if config.columnSpan != 1, let score = ev.stoolScore, let info = StoolScoreInfo.info(for: score) {
                        Text(info.label)
                            .font(.caption)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.brown.opacity(0.12), in: Capsule())
                    }
                    if config.columnSpan != 1, let note = ev.note, !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(ChineseFormat.timeOnly(ev.timestamp))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                    Button(role: .destructive) {
                        standaloneEventToDelete = ev
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除这条\(ev.type.displayName)记录")
                }
                .padding(.vertical, 2)
            }
        }
        .warmCard(palette, padding: 14, shape: config.shape)
    }

    // MARK: - 7. 本周迷你趋势卡

    private func weeklyMiniCard(_ config: PhoneHomeModuleConfig) -> some View {
        let report = cachedWeeklyReport
        let days = report.dailyBuckets.filter { $0.walkCount > 0 }.count
        let maxMinutes = Double(max(report.dailyBuckets.map(\.activeMinutes).max() ?? 0, 20))
        return NavigationLink {
            WalkStatsView()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.bar.fill")
                            .foregroundStyle(palette.accent)
                        Text(config.customTitle ?? (config.columnSpan == 1 ? "近 7 天" : "近 7 天出门 \(days) 天"))
                            .foregroundStyle(palette.primaryText)
                    }
                    .font(.subheadline.weight(.semibold))
                    Spacer()
                    if config.columnSpan != 1 {
                        Text("\(report.totalWalks) 次 · \(ChineseFormat.distance(report.totalDistanceMeters))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }

                Chart(report.dailyBuckets) { bucket in
                    BarMark(
                        x: .value("日", bucket.date, unit: .day),
                        y: .value("分钟", showWeek || reduceMotion ? (bucket.activeMinutes > 0 ? Double(bucket.activeMinutes) : maxMinutes * 0.14) : 0)
                    )
                    .foregroundStyle(bucket.activeMinutes > 0 ? palette.accent : palette.innerChip)
                    .cornerRadius(4)
                }
                .chartYScale(domain: 0...maxMinutes)
                .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: showWeek)
                .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: report.dailyBuckets.map(\.activeMinutes))
                .onAppear { showWeek = true }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { value in
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(ChineseFormat.shortMonthDay(d))
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }
                .chartYAxis(.hidden)
                .chartXAxis(config.columnSpan == 1 ? .hidden : .visible)
                .frame(height: config.columnSpan == 1 ? 48 : 68)
            }
            .warmCard(palette, padding: 14, shape: config.shape)
        }
        .buttonStyle(WalkPressStyle())
    }

    // MARK: - 8. 新增内置快览卡：狗狗体态与社会化快览 / 足迹快览

    private func dogProfileMiniCard(_ config: PhoneHomeModuleConfig) -> some View {
        let latestWeight = activeDog.flatMap { dog in allWeights.last { $0.dogID == dog.id } }
        let dogExposures = activeDog.map { dog in allExposures.filter { $0.dogID == dog.id } } ?? []
        let positiveByItem = Dictionary(grouping: dogExposures.filter { $0.reaction.isPositive }, by: \.itemID)
        let doneSocial = socialItems.filter { (positiveByItem[$0.id]?.count ?? 0) >= 3 }.count

        return Button {
            openPage(.dogs)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "pawprint.fill")
                        .foregroundStyle(palette.accent)
                    Text(config.customTitle ?? "\(activeDog?.name ?? "狗狗") 成长")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("体重：\(latestWeight.map { ChineseFormat.weight($0.kg) } ?? "未记录")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                    Text("社会化：\(doneSocial)/\(max(1, socialItems.count)) 达标")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .warmCard(palette, padding: 13, shape: config.shape)
        }
        .buttonStyle(.plain)
    }

    private func footprintsMiniCard(_ config: PhoneHomeModuleConfig) -> some View {
        let cityNames = walks.compactMap(\.cityName) + localHealthWalks.compactMap(\.cityName)
        let cities = Set(cityNames.filter { !$0.isEmpty }).count
        let totalMeters = walks.reduce(0.0) { $0 + $1.distanceMeters }
            + localHealthWalks.reduce(0.0) { $0 + $1.distanceMeters }
        return Button {
            openPage(.footprints)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "map.fill")
                        .foregroundStyle(palette.secondaryAccent)
                    Text(config.customTitle ?? "足迹地图")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(settings.homeLabel.isEmpty ? "已探索 \(cities) 座城市" : "家 · \(settings.homeLabel)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                    Text("累计 \(ChineseFormat.distance(totalMeters))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .warmCard(palette, padding: 13, shape: config.shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 9. Agent 原创自定义卡片渲染器（5 种纯数据模板）

    private func agentCustomCardView(_ card: AgentCustomCardSpec, config: PhoneHomeModuleConfig) -> some View {
        let isHalfWidth = config.columnSpan == 1
        let cardAccent = card.accentHex.flatMap { Color(hex: $0) } ?? palette.accent
        let customBg = card.backgroundHex.flatMap { Color(hex: $0) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let icon = card.icon {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(cardAccent)
                }
                Text(card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if let badge = card.badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(cardAccent.opacity(0.15), in: Capsule())
                        .foregroundStyle(cardAccent)
                }
                Spacer(minLength: 0)
            }

            if let subtitle = card.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch card.template {
            case .note:
                if !card.items.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(card.items) { item in
                            HStack(spacing: 6) {
                                if let icon = item.icon {
                                    Image(systemName: icon).font(.caption2).foregroundStyle(cardAccent)
                                }
                                Text(item.label).font(.caption).foregroundStyle(palette.primaryText)
                                Spacer()
                                if let val = item.value {
                                    Text(val).font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryText)
                                }
                            }
                        }
                    }
                }

            case .metrics:
                let cols = isHalfWidth ? 1 : min(max(1, card.items.count), 3)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                    ForEach(card.items) { item in
                        let itemTint = item.tintHex.flatMap { Color(hex: $0) } ?? cardAccent
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.label)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                            Text(item.value ?? "—")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(itemTint)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(palette.innerChip, in: RoundedRectangle(cornerRadius: max(10, palette.cardRadius - 8), style: .continuous))
                    }
                }

            case .checklist:
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(card.items) { item in
                        let done = item.done ?? false
                        HStack(spacing: 8) {
                            Image(systemName: item.icon ?? (done ? "checkmark.circle.fill" : "circle"))
                                .font(.caption)
                                .foregroundStyle(done ? cardAccent : palette.secondaryText)
                            Text(item.label)
                                .font(.caption)
                                .foregroundStyle(done ? palette.secondaryText : palette.primaryText)
                                .strikethrough(done)
                            Spacer()
                            if let val = item.value {
                                Text(val).font(.caption2).foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }

            case .progress:
                if let value = card.progressValue {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: value)
                            .tint(cardAccent)
                        HStack {
                            Text("\(Int((value * 100).rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(cardAccent)
                            Spacer()
                            if let first = card.items.first {
                                Text("\(first.label) \(first.value ?? "")")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }

            case .actionLauncher:
                let cols = isHalfWidth ? 1 : min(max(1, card.items.count), 2)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                    ForEach(card.items) { item in
                        let btnTint = item.tintHex.flatMap { Color(hex: $0) } ?? cardAccent
                        Button {
                            if let act = item.action {
                                performAgentAction(act)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.icon ?? item.action?.defaultSymbol ?? "sparkles")
                                    .font(.caption.weight(.semibold))
                                Text(item.label)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 8)
                            .background(btnTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(btnTint)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .warmCard(palette, padding: 14, customBackground: customBg, shape: config.shape)
    }

    // MARK: - 10. 遛狗时间线

    private func recentWalksSection(_ config: PhoneHomeModuleConfig) -> some View {
        let groupedEvents = eventsByWalkID
        enum TimelineItem: Identifiable {
            case synced(WalkEntity)
            case localHealth(LocalHealthWalkEntity)
            var id: UUID {
                switch self {
                case .synced(let w): w.id
                case .localHealth(let lw): lw.id
                }
            }
            var startDate: Date {
                switch self {
                case .synced(let w): w.startDate
                case .localHealth(let lw): lw.startDate
                }
            }
        }
        let merged = (walks.map(TimelineItem.synced) + localHealthWalks.map(TimelineItem.localHealth))
            .sorted { $0.startDate > $1.startDate }
        let displayedItems: [TimelineItem] = {
            if let maxCount = config.maxItems {
                return Array(merged.prefix(maxCount))
            }
            return merged
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(config.customTitle ?? "遛狗时间线")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text("共 \(merged.count) 次")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.top, 4)

            if merged.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "pawprint.fill")
                        .font(.largeTitle)
                        .foregroundStyle(palette.accent.opacity(0.45))
                    Text("还没有遛狗记录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text("戴上 Apple Watch 或点上方「\(activeDog.map { "带 \($0.name) 出门遛狗" } ?? "开始遛狗")」，即可记录轨迹、时长与沿途排泄点。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 18)
                .warmCard(palette, padding: 8, shape: config.shape)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(displayedItems) { item in
                        switch item {
                        case .synced(let walk):
                            NavigationLink {
                                WalkDetailView(walk: walk)
                            } label: {
                                WalkTimelineRow(
                                    walk: walk,
                                    link: healthLinks.first { $0.walkID == walk.id },
                                    events: groupedEvents[walk.id] ?? [],
                                    dogs: dogs,
                                    palette: palette,
                                    hiddenElements: Set(config.hiddenElements ?? []),
                                    cardShape: config.shape,
                                    narrow: config.columnSpan == 1
                                )
                            }
                            .buttonStyle(.plain)
                        case .localHealth(let localWalk):
                            NavigationLink {
                                LocalHealthWalkDetailView(walk: localWalk)
                            } label: {
                                LocalHealthWalkTimelineRow(
                                    walk: localWalk,
                                    dogs: dogs,
                                    palette: palette,
                                    cardShape: config.shape,
                                    narrow: config.columnSpan == 1,
                                    hideWalker: config.isElementHidden("walkerName")
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func statusBannerView(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: session.undoableEventID == nil ? "info.circle" : "checkmark.circle.fill")
                .foregroundStyle(palette.accent)
            Text(text)
                .font(.footnote)
                .foregroundStyle(palette.primaryText)
            Spacer()
            if session.undoableEventID != nil {
                Button("撤销") { session.undoLastStandaloneEvent() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .fixedSize()
            }
            Button {
                session.statusBanner = nil
                session.lastWatchSyncMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭状态提示")
        }
        .warmCard(palette, padding: 12)
    }
}

struct WalkTimelineRow: View {
    let walk: WalkEntity
    let link: LocalHealthLinkEntity?
    let events: [WalkEventEntity]
    let dogs: [DogEntity]
    let palette: DogWalkThemePalette
    var hiddenElements: Set<String> = []
    var cardShape: PhoneHomeModuleShape?
    var narrow = false

    private var dogNames: String {
        walk.participantNames(in: dogs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            (narrow ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(walk.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    let metaParts = [
                        ChineseFormat.dateTime(walk.startDate),
                        dogNames,
                        hiddenElements.contains("walkerName") ? nil : walk.walkerName
                    ].compactMap { $0 }
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                HStack(spacing: 6) {
                    if !hiddenElements.contains("photoIcon"), walk.photoCount > 0 {
                        Image(systemName: "photo")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryAccent)
                            .accessibilityLabel("包含照片")
                    }
                    if !hiddenElements.contains("sourceBadge") {
                        Text(walk.source.displayName + (walk.source == .phone || walk.source == .watch ? " 发起" : ""))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.innerChip, in: Capsule())
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }

            (narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 16))) {
                Label(ChineseFormat.duration(TimeInterval(walk.activeSeconds)), systemImage: "clock")
                if walk.source != .collar { Label(ChineseFormat.distance(walk.distanceMeters), systemImage: "figure.walk") }
                if !hiddenElements.contains("pottyCounts") {
                    let peeCount = events.filter { $0.type == .pee }.count
                    let poopCount = events.filter { $0.type == .poop }.count
                    if peeCount > 0 {
                        Label("\(peeCount)", systemImage: "drop.fill")
                            .foregroundStyle(.blue)
                    }
                    if poopCount > 0 {
                        Label("\(poopCount)", systemImage: "leaf.fill")
                            .foregroundStyle(.brown)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText.opacity(0.6))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)
            if !hiddenElements.contains("sourceBadge") {
                let summary = walk.activitySummary()
                let helper = walk.source == .watch ? "iPhone" : "Apple Watch"
                let hasPulse = link?.pulseFromWorkout == true || (link?.watchPulseCount ?? 0) > 0 || (link?.healthSampleCount ?? 0) > 0
                let assisted = (link?.helperFixes ?? 0) > 0
                if assisted || hasPulse || summary.dogActivity != nil || walk.dogDistanceMeters != nil {
                    Divider()
                    (narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))) {
                        if assisted || hasPulse {
                            let workoutOnly = link?.pulseFromWorkout == true && !assisted
                            let source = workoutOnly ? "Apple 健康" : helper
                            let evidence = (link?.fusedFixes ?? 0) > 0 ? "已融合" : (assisted ? "辅助定位" : "心率")
                            Label(source + " · " + evidence,
                                  systemImage: workoutOnly ? "heart" : (walk.source == .watch ? "iphone" : "applewatch"))
                            if hasPulse, let bpm = link?.averageHeartRate {
                                Label("\(Int(bpm.rounded()))", systemImage: "heart.fill").foregroundStyle(.pink)
                            }
                        }
                        if let activity = summary.dogActivity {
                            Label("项圈 " + ChineseFormat.distance(activity.fusedDistanceMeters), systemImage: "pawprint.fill")
                                .foregroundStyle(palette.accent)
                        } else if walk.dogDistanceMeters != nil {
                            Label("项圈 · 部分数据", systemImage: "pawprint")
                        }
                    }.font(.caption.weight(.medium)).foregroundStyle(palette.secondaryText)
                }
            }
        }
        .warmCard(palette, padding: 14, shape: cardShape)
    }
}

struct LocalHealthWalkTimelineRow: View {
    let walk: LocalHealthWalkEntity
    let dogs: [DogEntity]
    let palette: DogWalkThemePalette
    var cardShape: PhoneHomeModuleShape?
    var narrow = false
    var hideWalker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            (narrow ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(walk.placeName?.isEmpty == false ? walk.placeName! : (walk.cityName ?? "Apple 健康补录"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text([ChineseFormat.dateTime(walk.startDate), walk.participantNames(in: dogs), hideWalker ? nil : walk.walkerName].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Label("仅本机 · 健康", systemImage: "lock.shield.fill")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.innerChip, in: Capsule())
                    .foregroundStyle(palette.secondaryText)
            }

            (narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 16))) {
                Label(ChineseFormat.duration(TimeInterval(walk.activeSeconds)), systemImage: "clock")
                Label(ChineseFormat.distance(walk.distanceMeters), systemImage: "figure.walk")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText.opacity(0.6))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)
        }
        .warmCard(palette, padding: 14, shape: cardShape)
    }
}

struct DogAvatarCircle: View {
    let dog: DogEntity?
    let size: CGFloat

    var body: some View {
        Group {
            if let data = dog?.avatarData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.accentColor.opacity(0.16)
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: size * 0.44))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

struct QuickPoopSheet: View {
    let onConfirm: (Int?, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedScore: Int? = 2
    @State private var note = ""

    var body: some View {
        NavigationStack {
            DogWalkForm {
                Section("便便性状（1–7 分，可选）") {
                    ForEach(StoolScoreInfo.all, id: \.score) { item in
                        Button {
                            selectedScore = (selectedScore == item.score) ? nil : item.score
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.label)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(item.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedScore == item.score {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
                Section("备注（可选）") {
                    TextField("例如：草坪边、量正常", text: $note)
                }
            }
            .navigationTitle("记录便便")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onConfirm(selectedScore, note.isEmpty ? nil : note)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct ManualWalkEntrySheet: View {
    let defaultDogID: UUID?
    var firstDogName = ""
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(WalkSessionManager.self) private var session

    @Query(sort: \DogEntity.createdAt) private var dogs: [DogEntity]
    @Query(sort: \WalkerEntity.createdAt) private var walkers: [WalkerEntity]

    @State private var startDate = Date().addingTimeInterval(-900)
    @State private var durationMinutes = 15
    @State private var distanceKmText = "0.8"
    @State private var placeName = ""
    @State private var cityName = ""
    @State private var note = ""
    @State private var selectedDogIDs: Set<UUID> = []
    @State private var selectedWalkerID: UUID?

    private var parsedDistanceKm: Double? {
        let trimmed = distanceKmText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let v = Double(normalized), v.isFinite, v >= 0, v <= 200 else { return nil }
        return v
    }

    var body: some View {
        NavigationStack {
            DogWalkForm {
                Section("时间与时长") {
                    DatePicker("开始时间", selection: $startDate)
                    Stepper("时长：\(durationMinutes) 分钟", value: $durationMinutes, in: 1...300)
                    HStack {
                        Text("距离（公里）")
                        Spacer()
                        TextField("0.8", text: $distanceKmText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    if parsedDistanceKm == nil {
                        Text("请输入 0–200 之间的有效公里数")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Section("地点与参与对象") {
                    TextField("地点名（如：小区草坪 / 滨海公园）", text: $placeName)
                    TextField("城市（可选，如：上海、深圳）", text: $cityName)
                    if !walkers.isEmpty {
                        Picker("遛狗人", selection: $selectedWalkerID) {
                            ForEach(walkers) { w in
                                Text(w.name).tag(Optional(w.id))
                            }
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
                }
                Section("备注") {
                    TextField("记录这次出门的小事", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .alert("保存失败，请检查储存空间后重试。", isPresented: $saveFailed) {
                Button("知道了", role: .cancel) {}
            }
            .navigationTitle("补录遛狗")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let defaultDogID { selectedDogIDs = [defaultDogID] }
                selectedWalkerID = walkers.first(where: \.isMe)?.id ?? walkers.first?.id
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let km = parsedDistanceKm else { return }
                        if dogs.isEmpty {
                            guard let dog = session.firstDog(name: firstDogName) else {
                                saveFailed = true
                                return
                            }
                            selectedDogIDs = [dog.id]
                        }
                        let distMeters = km * 1000
                        let secs = durationMinutes * 60
                        let walker = walkers.first { $0.id == selectedWalkerID }
                        let entity = WalkEntity(
                            startDate: startDate,
                            endDate: startDate.addingTimeInterval(Double(secs)),
                            activeSeconds: secs,
                            distanceMeters: distMeters,
                            source: .phone,
                            walkerID: walker?.id,
                            walkerName: walker?.name ?? "我",
                            dogIDs: Array(selectedDogIDs),
                            placeName: placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : placeName.trimmingCharacters(in: .whitespacesAndNewlines),
                            cityName: cityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : cityName.trimmingCharacters(in: .whitespacesAndNewlines),
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        context.insert(entity)
                        guard PersistenceHelper.save(context) else {
                            context.delete(entity)
                            saveFailed = true
                            return
                        }
                        session.afterDataChanged(context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(parsedDistanceKm == nil)
                }
            }
        }
    }
}
