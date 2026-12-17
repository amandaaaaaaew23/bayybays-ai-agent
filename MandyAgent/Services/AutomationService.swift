import Foundation
import Observation
import UserNotifications

extension Notification.Name {
    static let mandyShortcutPrompt = Notification.Name("mandyShortcutPrompt")
}

/// Mesin Automation Custom dalam aplikasi (saat app aktif / saat launch / manual / Shortcuts).
@Observable
@MainActor
final class AutomationService {
    var runningRuleIDs: Set<UUID> = []
    private var tickerTask: Task<Void, Never>?
    private var didRunOnLaunchThisSession = false

    /// Callback dari AppStore untuk menjalankan rule: (AutomationRule) -> String ringkasan hasil
    var executeRuleHandler: ((AutomationRule) async -> String)?
    /// Callback untuk menyimpan pembaruan lastRunAt / lastResultSummary ke AppSettings
    var updateRuleStateHandler: ((UUID, Date, String) -> Void)?
    /// Provider daftar rule saat ini
    var rulesProvider: (() -> [AutomationRule])?

    func startForegroundScheduler() {
        guard tickerTask == nil else { return }
        tickerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.didRunOnLaunchThisSession {
                self.didRunOnLaunchThisSession = true
                await self.checkAndRunLaunchRules()
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000) // Cek tiap 30 detik saat aktif
                if Task.isCancelled { break }
                await self.tickScheduledRules()
            }
        }
    }

    func stopScheduler() {
        tickerTask?.cancel()
        tickerTask = nil
    }

    private func checkAndRunLaunchRules() async {
        let rules = (rulesProvider?() ?? []).filter { $0.enabled && $0.triggerKind == "onLaunch" }
        for rule in rules {
            await runNow(rule)
        }
    }

    private func tickScheduledRules() async {
        let now = Date()
        let cal = Calendar.current
        let rules = (rulesProvider?() ?? []).filter(\.enabled)

        for rule in rules {
            if runningRuleIDs.contains(rule.id) { continue }
            switch rule.triggerKind {
            case "interval":
                let minInterval = TimeInterval(max(rule.intervalMinutes, 1) * 60)
                if let last = rule.lastRunAt {
                    if now.timeIntervalSince(last) >= minInterval {
                        await runNow(rule)
                    }
                } else {
                    await runNow(rule)
                }

            case "daily":
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
                guard comps.hour == rule.dailyHour && comps.minute == rule.dailyMinute else { continue }
                if let last = rule.lastRunAt, cal.isDate(last, inSameDayAs: now) {
                    continue
                }
                await runNow(rule)

            default:
                break
            }
        }
    }

    @discardableResult
    func runNow(_ rule: AutomationRule) async -> String {
        guard !runningRuleIDs.contains(rule.id) else {
            return "Automation '\(rule.name)' sedang berjalan."
        }
        runningRuleIDs.insert(rule.id)
        defer { runningRuleIDs.remove(rule.id) }

        let resultText = await (executeRuleHandler?(rule) ?? "Handler automation belum siap.")
        let summary = String(resultText.replacingOccurrences(of: "\n", with: " ").prefix(220))
        let finishedAt = Date()
        updateRuleStateHandler?(rule.id, finishedAt, summary)

        if rule.notifyOnFinish {
            await sendLocalNotification(title: "Automation: \(rule.name)", body: summary)
        }
        return resultText
    }

    private func sendLocalNotification(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body.isEmpty ? "Selesai dijalankan." : body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(identifier: "auto-\(UUID().uuidString)", content: content, trigger: trigger)
        try? await center.add(req)
    }
}
