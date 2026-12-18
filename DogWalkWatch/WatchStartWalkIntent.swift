import AppIntents
import DogWalkCore
import Foundation

enum WatchDogWalkStyle: String, AppEnum {
    case outdoorWalk

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "遛狗模式"
    static let caseDisplayRepresentations: [WatchDogWalkStyle: DisplayRepresentation] = [
        .outdoorWalk: DisplayRepresentation(title: "户外遛狗", image: .init(systemName: "figure.walk"))
    ]
}

/// 遛狗进行中再次按 Apple Watch Ultra 操作按钮时触发：一键随手标记尿尿（零触屏单手打点）。
struct WatchActionButtonQuickMarkIntent: AppIntent {
    static let title: LocalizedStringResource = "遛狗中快捷打点"
    static let description = IntentDescription("遛狗进行中按手表操作按钮快速记一次尿尿。")

    @MainActor
    func perform() async throws -> some IntentResult {
        if WatchWorkoutManager.shared.showingWalk {
            WatchWorkoutManager.shared.logEvent(type: .pee)
        }
        return .result(actionButtonIntent: WatchActionButtonQuickMarkIntent())
    }
}

/// 支持 Apple Watch Ultra 操作按钮（Action Button）一键开启遛狗，并把后续按压映射为单手快捷打点。
struct WatchStartDogWalkIntent: StartWorkoutIntent {
    static let title: LocalizedStringResource = "开始遛狗"
    static let description = IntentDescription("通过手表操作按钮一键开始记录遛狗轨迹。")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "运动样式")
    var workoutStyle: WatchDogWalkStyle

    static var suggestedWorkouts: [WatchStartDogWalkIntent] {
        [WatchStartDogWalkIntent(workoutStyle: .outdoorWalk)]
    }

    init() {
        self.workoutStyle = .outdoorWalk
    }

    init(workoutStyle: WatchDogWalkStyle) {
        self.workoutStyle = workoutStyle
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "带狗去 · 开始遛狗")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await WatchWorkoutManager.shared.startWalk()
        return .result(actionButtonIntent: WatchActionButtonQuickMarkIntent())
    }
}

struct WatchDogWalkShortcutsProvider: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .orange }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WatchStartDogWalkIntent(),
            phrases: [
                "用\(.applicationName)开始遛狗",
                "\(.applicationName)出门遛狗"
            ],
            shortTitle: "开始遛狗",
            systemImageName: "figure.walk"
        )
    }
}
