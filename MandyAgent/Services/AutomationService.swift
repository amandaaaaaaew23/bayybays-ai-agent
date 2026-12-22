import Foundation
import Observation
import UIKit
import UserNotifications

extension Notification.Name {
    static let mandyShortcutPrompt = Notification.Name("mandyShortcutPrompt")
}

/// RONDE36_B1_AUTOMATION_DEADLINE: kotak resume-sekali untuk race
/// hasil handler vs deadline vs pembatalan luar. attach terpisah agar
/// onCancel bisa menang sebelum continuation terpasang.
private final class AutomationOnceBox: @unchecked Sendable {
    // RONDE44_WAKEGATE_STRUCTURED: skip wakeGate terstruktur,
    // bukan prefix string yang bisa dipalsukan output LLM/shell.
    typealias Outcome = (output: String, isError: Bool, wakeGateSkip: Bool)?
    private let lock = NSLock()
    private var cont: CheckedContinuation<Outcome, Never>?
    private var pending: Outcome?
    private var resumed = false
    func attach(_ c: CheckedContinuation<Outcome, Never>) {
        lock.lock()
        if let p = pending { pending = nil; lock.unlock(); c.resume(returning: p) }
        else { cont = c; lock.unlock() }
    }
    @discardableResult
    func resumeOnce(with v: Outcome) -> Bool {
        lock.lock()
        if resumed { lock.unlock(); return false }
        resumed = true
        if let c = cont { cont = nil; lock.unlock(); c.resume(returning: v) }
        else { pending = v; lock.unlock() }
        return true
    }
}

/// Mesin Automation Custom dalam aplikasi (saat app aktif / saat launch / manual / Shortcuts).
@Observable
@MainActor
final class AutomationService {
    // RONDE135_AUTOMATION_RESTORE_GATE: automation adalah
    // permukaan eksekusi terjadwal/manual sejajar MCP ronde129/
    // JS ronde133/browser ronde134, tetapi sebelumnya hanya
    // tick/onLaunch yang digate launchGate ronde126 di pintu
    // masuk: runNow manual tanpa gate sama sekali (pintu tool/
    // headless ronde125 menolak isError sehingga run manual di
    // tengah restore dihitung GAGAL + backoff 60/300/1800
    // meracuni rule), loop tick/onLaunch mengecek gate sekali
    // lalu rule berikutnya jalan sesudah fence mulai di tengah
    // loop dengan racun backoff yang sama, handler in-flight
    // yang menyeberang swap mencap lastRunAt/summary ke
    // settings hasil restore (daily/interval dunia baru
    // tertekan) + notifikasi dunia lama, dan state in-memory
    // (failureCounts/nextRetryAt/completedLaunchRuleIDs/
    // didRunOnLaunchThisSession) menyeberang swap. Gate =
    // fence + jurnal bundle + artefak staging/rollback/jurnal
    // Drive (gate recovery ronde51, sama ronde134); generasi
    // diikat di pintu runRule.
    static var restoreBlocked135: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    static func restoreCrossed135(generation: Int) -> Bool {
        restoreBlocked135
            || PersistenceStore.currentRestoreGeneration != generation
    }
    /// RONDE135_AUTOMATION_RESTORE_GATE: state in-memory dunia
    /// lama dibuang; onLaunch ditekan fail-closed sampai launch
    /// app berikut agar rule shell/js dari backup tidak meledak
    /// otomatis sesudah restore (interval/daily tetap tick
    /// menurut lastRunAt hasil restore, perilaku lama).
    /// runningRuleIDs SENGAJA dipertahankan anti double-run
    /// zombie; penyelesaiannya ditahan ikatan generasi runRule.
    func purgeForRestore135() {
        completedLaunchRuleIDs.removeAll()
        didRunOnLaunchThisSession = true
        lastAttemptAt.removeAll()
        nextRetryAt.removeAll()
        failureCounts.removeAll()
        launchRecheckPending55 = false
    }

    var runningRuleIDs: Set<UUID> = []
    /// RONDE36_B1_AUTOMATION_DEADLINE: di atas cap timeout LLM 600 dtk.
    static let ruleDeadlineSeconds: UInt64 = 660
    private var tickerTask: Task<Void, Never>?
    private var didRunOnLaunchThisSession = false
    /// RONDE55_AUTOMATION_SINGLE_LOOP: loop onLaunch tidak boleh
    /// tumpang tindih (ticker 30 dtk + observer foreground).
    private var isCheckingLaunchRules55 = false
    private var launchRecheckPending55 = false
    /// Ronde 28 (C4): rule onLaunch yang sudah sukses sesi ini; retry
    /// sesudah gagal tidak menjalankan ulang yang sudah sukses.
    private var completedLaunchRuleIDs: Set<UUID> = []
    /// Ronde 28 (C4): percobaan terakhir + jadwal retry per rule,
    /// terpisah dari `lastRunAt` (yang hanya dicap sesudah sukses).
    /// In-memory saja: restart app = percobaan baru, daily yang gagal
    /// tetap due hari itu karena lastRunAt belum tercap.
    private var lastAttemptAt: [UUID: Date] = [:]
    private var nextRetryAt: [UUID: Date] = [:]
    private var failureCounts: [UUID: Int] = [:]
    private var foregroundObservers: [NSObjectProtocol] = []

    init() {
        // Ronde 28 (C4): onLaunch yang tertunda cold-launch background
        // dijalankan saat foreground pertama + protected data tersedia.
        let nc = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification] {
            foregroundObservers.append(nc.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSceneBecameActive()
                }
            })
        }
    }

    /// Ronde 29 (A5): callback hasil TERSTRUKTUR (output, isError)
    /// dari isErr asli handler — bukan heuristik string sentinel.
    var executeRuleHandler: ((AutomationRule) async -> (output: String, isError: Bool, wakeGateSkip: Bool))?
    /// Callback untuk menyimpan pembaruan lastRunAt / lastResultSummary ke AppSettings
    var updateRuleStateHandler: ((UUID, Date, String) -> Void)?
    /// Provider daftar rule saat ini
    var rulesProvider: (() -> [AutomationRule])?
    /// RONDE50_HISTORY_GATE: diisi AppStore; false = riwayat async
    /// belum merge, onLaunch/tick ditunda (ticker 30 dtk + retrigger
    /// sesudah merge menjalankannya).
    var launchGate: (() -> Bool)?

    func startForegroundScheduler() {
        // Ronde 28 (C4): dipanggil dari init AppStore, termasuk cold
        // launch background — onLaunch TIDAK jalan di sini kecuali
        // scene sudah .active + protected data tersedia.
        handleSceneBecameActive()
        guard tickerTask == nil else { return }
        tickerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000) // Cek tiap 30 detik saat aktif
                if Task.isCancelled { break }
                // Retry onLaunch gagal (backoff) + rule terjadwal.
                self.handleSceneBecameActive()
                await self.tickScheduledRules()
            }
        }
    }

    func stopScheduler() {
        tickerTask?.cancel()
        tickerTask = nil
    }

    /// Ronde 28 (C4): gerbang onLaunch — hanya saat scene .active DAN
    /// protected data tersedia (Keychain terbaca); selain itu ditunda
    /// sampai foreground pertama. Jalan sekali per sesi; rule yang
    /// gagal boleh retry sesudah backoff, yang sukses tidak diulang.
    func handleSceneBecameActive() {
        guard launchGate?() ?? true, // RONDE50_HISTORY_GATE
              !didRunOnLaunchThisSession,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        Task { @MainActor [weak self] in
            await self?.checkAndRunLaunchRules()
        }
    }

    private func checkAndRunLaunchRules() async {
        // RONDE55_AUTOMATION_SINGLE_LOOP: panggilan saat loop aktif
        // cukup menandai perlu-cek-ulang, bukan spawn loop paralel
        // yang menjalankan rule berikutnya bersamaan.
        if isCheckingLaunchRules55 { launchRecheckPending55 = true; return }
        isCheckingLaunchRules55 = true
        defer {
            isCheckingLaunchRules55 = false
            if launchRecheckPending55 && !didRunOnLaunchThisSession {
                launchRecheckPending55 = false
                Task { @MainActor [weak self] in
                    await self?.checkAndRunLaunchRules()
                }
            } else {
                launchRecheckPending55 = false
            }
        }
        guard !didRunOnLaunchThisSession,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        let rules = (rulesProvider?() ?? []).filter {
            $0.enabled && $0.triggerKind == "onLaunch"
                && !completedLaunchRuleIDs.contains($0.id)
        }
        var allSucceeded = true
        for rule in rules {
            // RONDE135_AUTOMATION_RESTORE_GATE: fence bisa mulai
            // saat rule sebelumnya di-await; sisa loop ditunda
            // tanpa racun backoff, bukan jalan di tengah swap.
            if Self.restoreBlocked135 { allSucceeded = false; break }
            if runningRuleIDs.contains(rule.id) { allSucceeded = false; continue }
            let outcome = await runRule(rule, respectBackoff: true, now: Date())
            if outcome.succeeded {
                completedLaunchRuleIDs.insert(rule.id)
            } else {
                allSucceeded = false
            }
        }
        // Semua sukses (atau tidak ada rule): onLaunch selesai sesi ini.
        // Ada yang gagal: tetap pending, retry lewat ticker/observer
        // sesudah backoff per rule.
        if allSucceeded { didRunOnLaunchThisSession = true }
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
        guard launchGate?() ?? true else { return } // RONDE50_HISTORY_GATE
        let rules = (rulesProvider?() ?? []).filter(\.enabled)

        for rule in rules {
            if Task.isCancelled { break }
            // RONDE135_AUTOMATION_RESTORE_GATE: sejajar loop
            // onLaunch; sisa rule tick ditunda ke tick berikut.
            if Self.restoreBlocked135 { break }
            if runningRuleIDs.contains(rule.id) { continue }
            switch rule.triggerKind {
            case "interval":
                let minInterval = TimeInterval(max(rule.intervalMinutes, 1) * 60)
                if let last = rule.lastRunAt {
                    if now.timeIntervalSince(last) >= minInterval {
                        _ = await runRule(rule, respectBackoff: true, now: now)
                    }
                } else {
                    _ = await runRule(rule, respectBackoff: true, now: now)
                }

            case "daily":
                // lastRunAt hanya tercap sesudah sukses (ronde 28), jadi
                // daily yang gagal tetap due hari itu; backoff menahan
                // retry agar tidak menghantam tiap tick 30 detik.
                if Self.shouldRunDaily(rule, now: now) {
                    _ = await runRule(rule, respectBackoff: true, now: now)
                }

            default:
                break
            }
        }
    }

    /// Jalan manual dari UI: bypass backoff (keputusan eksplisit user).
    @discardableResult
    func runNow(_ rule: AutomationRule) async -> String {
        // RONDE135_AUTOMATION_RESTORE_GATE: run manual eksplisit
        // pun tidak jalan di tengah swap dan tidak dihitung
        // gagal/backoff; user mengulang sesudah restore selesai.
        guard !Self.restoreBlocked135 else {
            return "RESTORE_IN_PROGRESS_RONDE135: automation '\(rule.name)' tidak dijalankan selama restore; coba lagi sesudah restore selesai."
        }
        return await runRule(rule, respectBackoff: false, now: Date()).text
    }

    /// Ronde 29 (A5): `lastRunAt` HANYA dicap sesudah sukses.
    /// Sukses/gagal murni dari isError terstruktur handler: output
    /// sah berawalan "Error:"/sentinel dengan isError=false adalah
    /// SUKSES. Satu-satunya pengecualian string: skip wakeGate sah
    /// (bukan sukses, bukan gagal — cek lagi 60 dtk, lastRunAt utuh).
    /// Retry maks 3 beruntun backoff 60/300/1800 dtk, lalu berhenti
    /// sampai jadwal berikut (daily besok / interval berikutnya /
    /// onLaunch sesi berikut); manual runNow tetap bypass.
    private func runRule(_ rule: AutomationRule, respectBackoff: Bool,
                         now: Date) async -> (text: String, succeeded: Bool) {
        // RONDE135_AUTOMATION_RESTORE_GATE: satu pintu semua
        // pemanggil (tick/onLaunch/manual); ditahan sebelum
        // state apa pun berubah, bukan kegagalan rule.
        guard !Self.restoreBlocked135 else {
            return ("RESTORE_IN_PROGRESS_RONDE135: automation '\(rule.name)' ditahan selama restore; dijalankan lagi sesudah restore selesai.", false)
        }
        let generation135 = PersistenceStore.currentRestoreGeneration
        guard !runningRuleIDs.contains(rule.id) else {
            return ("Automation '\(rule.name)' sedang berjalan.", false)
        }
        if respectBackoff, let retryAt = nextRetryAt[rule.id] {
            if now < retryAt {
                return ("Automation '\(rule.name)' menunggu retry sesudah gagal.", false)
            }
            // Jadwal berikut tercapai sesudah retry habis: hitungan
            // kegagalan beruntun direset untuk siklus jadwal baru.
            if (failureCounts[rule.id] ?? 0) > 3 {
                failureCounts[rule.id] = nil
                nextRetryAt[rule.id] = nil
            }
        }
        runningRuleIDs.insert(rule.id)
        // RONDE36_B1_AUTOMATION_DEADLINE: handler zombie yang kalah
        // race deadline tetap ditandai running sampai benar-benar
        // selesai (anti double-run); defer hanya melepas bila tidak.
        var keepRunningAfterReturn = false
        defer { if !keepRunningAfterReturn { runningRuleIDs.remove(rule.id) } }
        lastAttemptAt[rule.id] = now

        let resultText: String
        let isError: Bool
        var wakeGateSkip44 = false
        var cancelledExternally44 = false
        if let handler = executeRuleHandler {
            let box = AutomationOnceBox()
            let work = Task { @MainActor [weak self] in
                let r = await handler(rule)
                if !box.resumeOnce(with: r) {
                    // RONDE44_ZOMBIE_SUCCESS_STAMP: handler zombie yang
                    // akhirnya sukses tetap dicap lastRunAt agar rule
                    // tidak jalan dobel (side-effect dua kali).
                    // RONDE135_AUTOMATION_RESTORE_GATE: zombie
                    // dunia lama tidak mencap rule dunia restore.
                    if !r.isError && !r.wakeGateSkip
                        && !Self.restoreCrossed135(generation: generation135) {
                        self?.failureCounts[rule.id] = nil
                        self?.nextRetryAt[rule.id] = nil
                        self?.updateRuleStateHandler?(rule.id, Date(),
                            String(r.output.replacingOccurrences(of: "\n", with: " ").prefix(220)))
                    }
                    self?.runningRuleIDs.remove(rule.id)
                }
            }
            let timer = Task {
                try? await Task.sleep(
                    nanoseconds: Self.ruleDeadlineSeconds * 1_000_000_000)
                if !Task.isCancelled, box.resumeOnce(with: nil) {
                    work.cancel()
                }
            }
            let outcome = await withTaskCancellationHandler {
                await withCheckedContinuation { box.attach($0) }
            } onCancel: {
                if box.resumeOnce(with: nil) { work.cancel() }
            }
            timer.cancel()
            if let outcome {
                resultText = outcome.output
                isError = outcome.isError
                wakeGateSkip44 = outcome.wakeGateSkip
            } else {
                // RONDE44_BG_EXPIRATION_NOT_FAILURE: outcome nil karena
                // task luar dibatalkan (expiration BGTask) bukan
                // kegagalan rule; deadline 660 dtk murni tetap gagal.
                cancelledExternally44 = Task.isCancelled
                keepRunningAfterReturn = true
                resultText = "AUTOMATION_DEADLINE_RONDE36: rule melewati deadline \(Self.ruleDeadlineSeconds) dtk atau dibatalkan; handler dibatalkan kooperatif, rule tetap terkunci sampai handler berhenti."
                isError = true
            }
        } else {
            resultText = "Handler automation belum siap."
            isError = true
        }
        // RONDE135_AUTOMATION_RESTORE_GATE: handler menyeberang
        // swap (termasuk deadline/cancel di tengah fence) =
        // hasil ditahan utuh: tanpa cap lastRunAt, notifikasi,
        // hitungan gagal, maupun jadwal retry dunia lama.
        // runningRuleIDs tetap dilepas defer/zombie seperti biasa.
        if Self.restoreCrossed135(generation: generation135) {
            return ("RESTORE_IN_PROGRESS_RONDE135: hasil automation '\(rule.name)' ditahan karena restore berjalan di tengah eksekusi; periksa ulang sesudah restore selesai.", false)
        }
        let summary = String(resultText.replacingOccurrences(of: "\n", with: " ").prefix(220))

        if wakeGateSkip44 {
            nextRetryAt[rule.id] = Date().addingTimeInterval(60)
            return (resultText, false)
        }
        if cancelledExternally44 {
            nextRetryAt[rule.id] = Date().addingTimeInterval(60)
            return (resultText, false)
        }
        if !isError {
            failureCounts[rule.id] = nil
            nextRetryAt[rule.id] = nil
            updateRuleStateHandler?(rule.id, Date(), summary)
            if rule.notifyOnFinish {
                await sendLocalNotification(title: "Automation: \(rule.name)", body: summary)
            }
            return (resultText, true)
        }
        let failures = (failureCounts[rule.id] ?? 0) + 1
        failureCounts[rule.id] = failures
        let retryBackoffs: [TimeInterval] = [60, 300, 1800]
        if failures <= retryBackoffs.count {
            nextRetryAt[rule.id] = Date().addingTimeInterval(
                retryBackoffs[failures - 1])
        } else {
            nextRetryAt[rule.id] = Self.nextScheduleDate(for: rule, from: Date())
        }
        return (resultText, false)
    }

    /// Jadwal berikut sesudah retry habis (A5).
    static func nextScheduleDate(for rule: AutomationRule,
                                 from now: Date,
                                 calendar: Calendar = .current) -> Date {
        switch rule.triggerKind {
        case "daily":
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            return calendar.date(
                bySettingHour: rule.dailyHour, minute: rule.dailyMinute,
                second: 0, of: tomorrow) ?? tomorrow
        case "interval":
            return now.addingTimeInterval(
                TimeInterval(max(rule.intervalMinutes, 1) * 60))
        default:
            // onLaunch/manual: berhenti sesi ini; restart app = siklus baru.
            return .distantFuture
        }
    }

    /// Ronde 20 (Carbon): judul satu baris maks 120B, body maks
    /// 512B, kontrol ASCII dibuang (body mempertahankan \n),
    /// selaras BackgroundKeepAlive.notifyTaskFinished ronde 18.
    nonisolated static func sanitizedNotification(title: String, body: String)
        -> (title: String, body: String) {
        var t = ""
        var lastWasSpace = true
        for scalar in title.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\t" {
                if !lastWasSpace { t.append(" "); lastWasSpace = true }
            } else if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            } else {
                t.unicodeScalars.append(scalar)
                lastWasSpace = scalar == " "
            }
        }
        let cleanTitle = PersistenceStore.capUTF8(
            t.trimmingCharacters(in: .whitespaces), maxBytes: 120)
        var b = ""
        for scalar in body.unicodeScalars {
            if scalar == "\r" {
                if !b.hasSuffix("\n") { b.append("\n") }
            } else if (scalar.value < 0x20 && scalar != "\n")
                        || scalar.value == 0x7F {
                continue
            } else {
                b.unicodeScalars.append(scalar)
            }
        }
        let cleanBody = PersistenceStore.capUTF8(b, maxBytes: 512)
        return (cleanTitle.isEmpty ? "bays.Ai Automation" : cleanTitle,
                cleanBody.isEmpty ? "Selesai dijalankan." : cleanBody)
    }

    private func sendLocalNotification(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let clean = Self.sanitizedNotification(title: title, body: body)
        let content = UNMutableNotificationContent()
        content.title = clean.title
        content.body = clean.body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(identifier: "auto-\(UUID().uuidString)", content: content, trigger: trigger)
        try? await center.add(req)
    }
}
