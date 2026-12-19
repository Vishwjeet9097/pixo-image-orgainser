import UserNotifications

enum ReminderService {
    private static let identifier = "folio.evening"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func isAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    /// Re-schedules the nightly reminder using the latest suggestion. Call after the library index loads or cleanups complete.
    static func refresh(suggestion: MonthSummary?) async {
        let defaults = UserDefaults.standard
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard defaults.bool(forKey: SettingsKey.reminderEnabled) else { return }

        let minutes = defaults.object(forKey: SettingsKey.reminderMinutes) as? Int ?? 21 * 60
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Time for a quick tidy")
        if let s = suggestion {
            let localized = AttributedString(localized: "Sort \(s.key.title): ^[\(s.count) photo](inflect: true) waiting.")
            content.body = String(localized.characters)
        } else {
            content.body = String(localized: "Pick a month and clear some space.")
        }
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: minutes / 60, minute: minutes % 60), repeats: true)
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }
}
