import DogWalkCore
import SwiftData
import SwiftUI

private enum RootSheet: Identifiable {
    case activeWalk
    case importPreview(ImportPreviewSummary)

    var id: String {
        switch self {
        case .activeWalk:
            return "active-walk"
        case .importPreview(let summary):
            return "import-\(summary.id.uuidString)"
        }
    }
}

struct RootTabView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var pendingImportPreview: ImportPreviewSummary?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppSettingsStore.self) private var settings
    @Environment(WalkSessionManager.self) private var session
    @Environment(AgentExportService.self) private var agentSync

    @State private var selectedTab: AppTabKind = .walks
    @State private var hasAppliedDefaultTab = false
    @State private var activeSheet: RootSheet?

    private var palette: DogWalkThemePalette {
        DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: colorScheme)
    }

    private var visibleTabs: [AgentTabConfig] {
        let enabled = settings.uiLayout.effectiveNavigationTabs.filter(\.enabled)
        return enabled.isEmpty ? AgentUILayoutSpec.defaultTabs : enabled
    }

    private var isShowingActiveWalk: Bool {
        if case .activeWalk = activeSheet { return true }
        return false
    }

    private var showActiveWalkBinding: Binding<Bool> {
        Binding(
            get: { isShowingActiveWalk },
            set: { show in
                if show {
                    activeSheet = .activeWalk
                } else if case .activeWalk = activeSheet {
                    activeSheet = nil
                    session.shouldPresentActiveWalk = false
                }
            }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(visibleTabs) { tab in
                Tab(
                    tab.customTitle ?? tab.kind.defaultTitle,
                    systemImage: tab.customSymbol ?? tab.kind.defaultSymbol,
                    value: tab.kind
                ) {
                    tabContent(for: tab.kind)
                }
            }
        }
        .tint(palette.accent)
        .fontDesign(palette.fontDesign)
        .modifier(ActiveWalkBottomAccessoryModifier(
            isEnabled: session.isRecording && !isShowingActiveWalk
        ) {
            activeWalkAccessoryBar
        })
        .sheet(item: $activeSheet, onDismiss: {
            if pendingImportPreview != nil {
                pendingImportPreview = nil
            }
            if session.shouldPresentActiveWalk {
                session.shouldPresentActiveWalk = false
            }
        }) { sheet in
            switch sheet {
            case .activeWalk:
                ActiveWalkView()
                    .tint(palette.accent)
                    .interactiveDismissDisabled(false)
            case .importPreview(let preview):
                ImportReviewSheet(preview: preview)
                    .tint(palette.accent)
            }
        }
        .onAppear {
            if !hasAppliedDefaultTab {
                hasAppliedDefaultTab = true
                #if DEBUG
                if let demoTab = StoreDemoFixtureLoader.requestedTab,
                   visibleTabs.contains(where: { $0.kind == demoTab }) {
                    selectedTab = demoTab
                    return
                }
                #endif
                if let def = settings.uiLayout.defaultTab, visibleTabs.contains(where: { $0.kind == def }) {
                    selectedTab = def
                } else if let first = visibleTabs.first {
                    selectedTab = first.kind
                }
            }
        }
        #if DEBUG
        .task {
            // Debug console only, explicitly scoped to a single local walk by
            // its GPX start. Never select another walk when the match fails.
            if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--check-phone-walk=") }),
               let stamp = Double(arg.dropFirst("--check-phone-walk=".count)),
               !DogWalkModelContainer.isStoreDemoMode, !session.isRecording {
                let matching = (try? context.fetch(FetchDescriptor<WalkEntity>()))?.filter {
                    $0.source == .phone && abs($0.startDate.timeIntervalSince1970 - stamp) < 0.01
                }
                guard matching?.count == 1, let walk = matching?.first,
                      let link = LocalHealthBoundary.link(for: walk.id, in: context), link.helperFixes != nil else {
                    print("WALK_CHECK unmatched")
                    return
                }
                let result = await HealthKitManager.shared.recoverWatchPulse(for: walk, in: context)
                let route = walk.dogMapRoute(legacyLeash: 0)
                let gap = CollarTimeline(metrics: walk.dogActivity, dog: route.points, owner: walk.routePoints)?.secondsWithoutFinalPosition
                print("WALK_CHECK \(result.status) workout=\(link.hkWorkoutID != nil) bpm=\(link.averageHeartRate?.rounded() ?? -1) samples=\(link.healthSampleCount ?? -1) workoutHR=\(link.pulseFromWorkout == true) energy=\(result.kilocalories?.rounded() ?? -1) workoutEnergy=\(result.workoutEnergy) needsEnergy=\(HealthKitManager.shared.needsEnergyAuthorization) watchMeters=\(result.watchDistance?.rounded() ?? -1) helper=\(link.helperFixes ?? -1) used=\(link.fusedFixes ?? -1) owner=\(walk.distanceMeters.rounded()) collar=\(walk.dogDistanceMeters ?? -1) gap=\(gap ?? -1)")
                return
            }
            guard ProcessInfo.processInfo.arguments.contains("--check-latest-collar"), !DogWalkModelContainer.isStoreDemoMode else { return }
            guard let walk = try? context.fetch(FetchDescriptor<WalkEntity>()).max(by: { $0.startDate < $1.startDate }), walk.collarReplay() != nil else {
                print("COLLAR_CHECK unmatched")
                return
            }
            let result = await HealthKitManager.shared.recoverWatchPulse(for: walk, in: context)
            let link = LocalHealthBoundary.link(for: walk.id, in: context)
            print("COLLAR_CHECK \(walk.source.rawValue) \(result.status) workout=\(link?.hkWorkoutID != nil) pulse=\(link?.averageHeartRate != nil) fusionKnown=\(link?.fusedFixes != nil)")
        }
        #endif
        .onChange(of: visibleTabs.map(\.kind)) { _, kinds in
            if !kinds.contains(selectedTab), let first = kinds.first {
                selectedTab = first
            }
        }
        .onChange(of: pendingImportPreview?.id) { _, _ in
            if let preview = pendingImportPreview {
                activeSheet = .importPreview(preview)
            }
        }
        .onChange(of: session.shouldPresentActiveWalk) { _, shouldOpen in
            if shouldOpen && session.isRecording {
                activeSheet = .activeWalk
            }
        }
        .onChange(of: session.isRecording) { _, recording in
            if !recording, case .activeWalk = activeSheet {
                activeSheet = nil
                session.shouldPresentActiveWalk = false
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                session.processPendingWidgetCommands()
                agentSync.refreshInbox(settings: settings, context: context)
                if session.shouldPresentActiveWalk && session.isRecording {
                    activeSheet = .activeWalk
                }
            }
        }
    }

    @ViewBuilder
    private func tabContent(for kind: AppTabKind) -> some View {
        switch kind {
        case .walks:
            WalksHomeView(
                showActiveWalkSheet: showActiveWalkBinding,
                onSwitchTab: { selectedTab = $0 }
            )
        case .footprints:
            FootprintsAndTripsView()
        case .dogs:
            DogsHubView()
        case .settings:
            SettingsView(pendingImportPreview: $pendingImportPreview)
        }
    }

    private var activeWalkAccessoryBar: some View {
        Button {
            activeSheet = .activeWalk
        } label: {
            HStack(spacing: 10) {
                Image(systemName: session.isPaused ? "pause.fill" : "figure.walk")
                    .font(.headline)
                    .foregroundStyle(session.isPaused ? Color.orange : palette.accent)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: session.isPaused)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.isPaused ? "已暂停 · \(session.activeDogName)" : "正在遛 \(session.activeDogName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(ChineseFormat.clockTimer(TimeInterval(session.activeElapsedSeconds))) · \(ChineseFormat.distance(session.activeDistanceMeters))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("展开")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accent.opacity(0.16), in: Capsule())
                    .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(WalkPressStyle())
        .accessibilityLabel("展开正在进行的遛狗界面")
    }
}

private struct ActiveWalkBottomAccessoryModifier<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) {
                accessory()
            }
        } else {
            content.safeAreaInset(edge: .bottom) {
                if isEnabled {
                    accessory()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
        }
    }
}
