import DogWalkCore
import SwiftUI
import HealthKit
import WatchKit

final class DogWalkWatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            WatchWorkoutManager.shared.handlePhoneLaunch(workoutConfiguration)
        }
    }

    func handleActiveWorkoutRecovery() {
        Task { @MainActor in
            await WatchWorkoutManager.shared.recoverActiveWorkoutSession()
        }
    }
}

@main
struct DogWalkWatchApp: App {
    @WKApplicationDelegateAdaptor(DogWalkWatchAppDelegate.self) private var appDelegate
    @State private var manager = WatchWorkoutManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(\.locale, ChineseFormat.locale)
                .environment(manager)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { manager.handleSceneBecameActive() }
                }
        }
    }
}
