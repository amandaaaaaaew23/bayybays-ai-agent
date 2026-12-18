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

    /// Predikat daily catch-up tepat-sekali (ronde 7): jalan bila jam
    /// terjadwal hari ini sudah lewat dan belum jalan hari kalender ini.
    /// Sebelumnya hanya bila tick mendarat tepat di menit jadwal, jadi
    /// rule hilang sehari penuh bila app tidak aktif menit itu.
    /// Rule baru yang dibuat sesudah jam targetnya hari ini mulai besok,
    /// bukan meledak seketika (guard createdAt).
    static func shouldRunDaily(_ rule: AutomationRule, now: Date,
                               calendar: Calendar = .current) -> Bool {
        guard rule.enabled, rule.triggerKind == "daily" else { return false }
        guard let scheduledToday = calendar.date(
            bySettingHour: rule.dailyHour, minute: rule.dailyMinute,
            second: 0, of: now) else { return false }
        guard now >= scheduledToday else { return false }
        if let last = rule.lastRunAt {
            if calendar.isDate(last, inSameDayAs: now) || last >= scheduledToday {
                return false
            }
        } else if let createdAt = rule.createdAt, createdAt > scheduledToday {
            return false
        }
        return true
    }

    /// Tick rule terjadwal; dipanggil ticker foreground dan BG wake.
    func tickScheduledRules(now: Date = Date()) async {
        let rules = (rulesProvider?() ?? []).filter(\.enabled)

        for rule in rules {
            if Task.isCancelled { break }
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
                if Self.shouldRunDaily(rule, now: now) {
                    await runNow(rule)
                }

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
        // Claim-before-await (ronde 7): cap lastRunAt sebelum kerja async
        // agar ticker foreground dan BG wake yang balapan tidak menjalankan
        // rule yang sama dua kali; ringkasan final menimpa cap ini.
        updateRuleStateHandler?(rule.id, Date(), "Berjalan…")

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
