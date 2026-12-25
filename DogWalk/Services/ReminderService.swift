import DogWalkCore
import Foundation
import UserNotifications

@MainActor
final class ReminderService: NSObject {
    static let shared = ReminderService()

    private enum Identifier {
        static let dailyUnwalkedPrefix = "com.yunxuanwu.dogwalk.reminder.unwalked."
        static let poopOverdue = "com.yunxuanwu.dogwalk.reminder.poopOverdue"
        static let puppyCap = "com.yunxuanwu.dogwalk.reminder.puppyCap"
        static let autoEnd = "com.yunxuanwu.dogwalk.reminder.autoEnd"
    }

    func configureForegroundPresentation() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermissionIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            return true
        }
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func rescheduleAll(
        settings: AppSettingsStore,
        dogName: String,
        walkedToday: Bool,
        lastPoopDate: Date?
    ) async {
        let center = UNUserNotificationCenter.current()
        guard !DogWalkModelContainer.isStoreDemoMode else { return }
        var staleIDs = (0..<14).map { "\(Identifier.dailyUnwalkedPrefix)\($0)" }
        staleIDs.append(Identifier.poopOverdue)
        staleIDs.append("com.yunxuanwu.dogwalk.reminder.unwalked") // 清理旧版单日 ID
        center.removePendingNotificationRequests(withIdentifiers: staleIDs)

        // 仅在至少开启了一项提醒时才向用户申请通知权限，避免关闭提醒时仍弹窗打扰
        guard settings.unwalkedReminderEnabled || settings.poopOverdueReminderEnabled else {
            return
        }

        let granted = await requestPermissionIfNeeded()
        guard granted else { return }

        let cal = ChineseFormat.calendar

        // 1. 每日未遛提醒：滚动排定未来 7 天（当天已遛或已过设定时刻则从明天起排），确保多日未打开 App 依然每日提醒
        if settings.unwalkedReminderEnabled {
            var baseComps = cal.dateComponents([.year, .month, .day], from: .now)
            baseComps.hour = settings.unwalkedReminderHour
            baseComps.minute = settings.unwalkedReminderMinute
            if let todayTarget = cal.date(from: baseComps) {
                let startOffset = (walkedToday || todayTarget <= .now) ? 1 : 0
                for dayOffset in startOffset..<(startOffset + 7) {
                    guard let fireDate = cal.date(byAdding: .day, value: dayOffset, to: todayTarget) else { continue }
                    let triggerComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                    let content = UNMutableNotificationContent()
                    content.title = "今天还没带 \(dogName) 遛弯"
                    content.body = "记得出门走一圈，或在「带狗去」里记录今天的外出。"
                    content.sound = .default
                    let req = UNNotificationRequest(
                        identifier: "\(Identifier.dailyUnwalkedPrefix)\(dayOffset)",
                        content: content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: triggerComps, repeats: false)
                    )
                    try? await center.add(req)
                }
            }
        }

        // 2. 距上次便便过久提醒
        if settings.poopOverdueReminderEnabled, let lastPoopDate {
            let fireDate = lastPoopDate.addingTimeInterval(Double(settings.poopOverdueHours) * 3600)
            if fireDate > .now {
                let interval = max(60, fireDate.timeIntervalSinceNow)
                let content = UNMutableNotificationContent()
                content.title = "\(dogName) 已经 \(settings.poopOverdueHours) 小时没记便便了"
                content.body = "如果已经拉过，可以点一下控制中心或快捷指令补记一笔。"
                content.sound = .default
                let req = UNNotificationRequest(
                    identifier: Identifier.poopOverdue,
                    content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                )
                try? await center.add(req)
            }
        }
    }

    func sendPuppyCapReachedNotification(dogName: String, capMinutes: Int) async {
        let granted = await requestPermissionIfNeeded()
        guard granted else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(dogName) 已达到幼犬单次建议时长（\(capMinutes) 分钟）"
        content.body = "幼犬骨骼尚未完全闭合，建议适时返程休息。"
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: Identifier.puppyCap,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
    }

    func sendAutoEndSuggestionNotification(reason: AutoEndDetectionReason) async {
        let granted = await requestPermissionIfNeeded()
        guard granted else { return }
        let content = UNMutableNotificationContent()
        content.title = "看起来已经到家了？"
        content.body = reason.message
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: Identifier.autoEnd,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
    }
}

extension ReminderService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
