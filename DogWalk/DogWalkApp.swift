import DogWalkCore
import SwiftData
import SwiftUI

@main
struct DogWalkApp: App {
    private let container: ModelContainer
    @State private var settings = AppSettingsStore.shared
    @State private var session = WalkSessionManager.shared
    @State private var health = HealthKitManager.shared
    @State private var agentSync = AgentExportService.shared
    @State private var weather = WeatherService.shared
    @State private var cloudSync = CloudSyncService.shared
    @State private var collar = CollarBLEManager.shared
    @State private var pendingImportPreview: ImportPreviewSummary?
    @State private var openURLError: String?

    init() {
        let sharedContainer = DogWalkModelContainer.shared
        self.container = sharedContainer
        DogWalkModelContainer.seedInitialDataIfNeeded(context: sharedContainer.mainContext)
        #if DEBUG
        if DogWalkModelContainer.isStoreDemoMode {
            StoreDemoFixtureLoader.populateIfNeeded(
                context: sharedContainer.mainContext,
                settings: AppSettingsStore.shared,
                weather: WeatherService.shared
            )
        }
        #endif
        WalkSessionManager.shared.attach(modelContext: sharedContainer.mainContext)
        CloudSyncService.shared.attach(modelContext: sharedContainer.mainContext)
        CollarBLEManager.shared.attach(modelContext: sharedContainer.mainContext)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(pendingImportPreview: $pendingImportPreview)
                .environment(\.locale, ChineseFormat.locale)
                .environment(settings)
                .environment(session)
                .environment(health)
                .environment(agentSync)
                .environment(weather)
                .environment(cloudSync)
                .environment(collar)
                .preferredColorScheme(DogWalkThemePalette.preferredColorScheme(for: settings.uiLayout))
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .alert("无法打开文件", isPresented: Binding(
                    get: { openURLError != nil },
                    set: { if !$0 { openURLError = nil } }
                )) {
                    Button("知道了", role: .cancel) {}
                } message: {
                    Text(openURLError ?? "")
                }
        }
        .modelContainer(container)
    }

    @MainActor
    private func handleIncomingURL(_ url: URL) {
        if url.scheme == "dogwalk" {
            let context = container.mainContext
            let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
            let target = dogs.first { $0.id == settings.selectedDogID } ?? dogs.first
            switch url.host {
            case "start":
                let guide = target.map { ExerciseGoalEngine.guidance(for: $0.toDTO()) }
                session.startPhoneWalk(
                    dogIDs: target.map { [$0.id] } ?? [],
                    dogName: target?.name ?? "狗狗",
                    puppyCapMinutes: guide?.singleWalkCapMinutes,
                    presentSheet: true
                )
            case "pee":
                session.logQuickEvent(type: .pee, dogID: session.isRecording ? nil : target?.id)
            case "poop":
                session.logQuickEvent(type: .poop, dogID: session.isRecording ? nil : target?.id)
            default:
                break
            }
            return
        }

        Task {
            do {
                pendingImportPreview = try await TransferImportExportService.parseImportFileAsync(url: url, container: container)
            } catch {
                openURLError = error.localizedDescription
            }
        }
    }
}
