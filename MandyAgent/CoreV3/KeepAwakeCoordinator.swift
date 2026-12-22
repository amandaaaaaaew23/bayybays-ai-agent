import Foundation
import UIKit

// MARK: - KeepAwakeCoordinator (CoreV3)
//
// Koordinator keep-awake dual-mode untuk tugas agent panjang:
//   Mode 1 (foreground): idle timer dimatikan agar layar tidak tidur
//     di tengah tugas yang sedang ditonton user.
//   Mode 2 (background): silent audio lewat BackgroundKeepAliveService
//     yang sudah ada, agar proses tetap hidup saat aplikasi di latar.
// Ditambah satu background task UIKit sebagai jembatan transisi
// foreground -> background. RONDE52_EXPIRATION_KEEPS_HOLD:
// expiration jembatan hanya mengakhiri bg-task itu sendiri, TIDAK
// melepas hold — melepas semua membunuh silent audio yang justru
// menjaga proses hidup di latar (tugas agent >30 dtk dibekukan).
//
// Kontrak pelepasan (semua jalur wajib bersih):
//   - release(reason:) menyeimbangkan acquire(reason:) per alasan,
//     dengan ref-count: alasan yang sama boleh di-acquire berulang.
//   - releaseAll() melepas semua alasan sekaligus (stop darurat).
//   - Timeout per alasan (acquire dengan batas waktu) melepas sendiri.
//   - Notifikasi willTerminate melepas semua sebelum proses mati.
//   - Expiration background task hanya mengakhiri jembatan;
        //     hold + silent audio tetap (ronde52).
//   - Nilai isIdleTimerDisabled SEBELUM acquire pertama dipulihkan,
//     bukan dipaksa false — menghormati pengaturan pemanggil lain.
//
// Semua state di MainActor; tidak ada akses dari thread lain.

@MainActor
final class KeepAwakeCoordinator {

    static let shared = KeepAwakeCoordinator()
    static let ronde31Marker = "ronde31-keepawake-clamp-token"

    /// Mode yang sedang benar-benar aktif saat ini.
    enum Mode: String {
        case off
        case idleTimerOnly = "layar"
        case silentBackgroundOnly = "latar senyap"
        case dual = "layar + latar senyap"
    }

    // MARK: State

    /// Ref-count per alasan: alasan -> berapa kali di-acquire.
    private var counts: [String: Int] = [:]
    /// RONDE53_IDLE_ONLY: pegangan idle-timer saja (browser/MCP),
    /// tanpa silent audio; satu refcount idle bersama counts.
    private var idleOnlyCounts: [String: Int] = [:]
    private var background: BackgroundKeepAliveService?
    /// Nilai idle timer sebelum kita sentuh; dipulihkan saat kosong.
    private var idleTimerWasDisabled = false
    /// nonisolated(unsafe) agar expiration handler UIKit bisa
    /// endBackgroundTask SINKRON sebelum handler kembali (kontrak UIKit;
    /// ronde 7). Akses lain tetap MainActor; handler UIKit jalan di
    /// main thread, jadi tidak ada balapan nyata.
    nonisolated(unsafe) private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    /// Timeout per pegangan, bukan per alasan (ronde 7): acquire timeout
    /// kedua dengan alasan sama dulu menimpa task pertama sehingga satu
    /// hold menggantung selamanya.
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    /// ronde31-keepawake-clamp-token: token per-hold; timeout melepas
    /// hold-nya sendiri, release manual melepas hold tanpa-timeout dulu.
    private var holds: [(id: UUID, reason: String, timed: Bool)] = []
    private var observers: [NSObjectProtocol] = []
    // RONDE138_BG_RESTORE_GATE: hold agent pra-restore (counts/
    // holds/timeout/idle timer/bg-task jembatan) menyeberang
    // swap dan release lama bisa mencuri hold baru beralasan
    // sama. Gate sama ronde137/138; idleOnly MCP/browser
    // dipertahankan (pemilik berlanjut/timer terbatas, flag
    // held mereka tidak boleh desync) dan acquireIdleOnly
    // tetap bebas karena pintu pemiliknya sudah ter-gate.
    private var staleReleaseDebt138: [String: Int] = [:]
    static var restoreBlocked138: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    /// RONDE138_BG_RESTORE_GATE: hold agent dunia lama dibuang
    /// di kedua situs purge; release lama membayar utang ini.
    func purgeForRestore138() {
        for (key, count) in counts {
            staleReleaseDebt138[key, default: 0] += count
            background?.release(reason: key)
        }
        counts.removeAll()
        holds.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        if idleOnlyCounts.isEmpty { restoreIdleTimer() }
        else { applyIdleTimer() }
        endBackgroundTask()
        lastReleaseReason = "restore"
        lastChangeAt = Date()
    }
    private(set) var lastChangeAt: Date?
    private(set) var lastReleaseReason: String?

    private init() {
        installLifecycleObservers()
    }

    // MARK: Introspeksi

    var isActive: Bool { !counts.isEmpty }
    var activeReasons: [String] { counts.keys.sorted() }
    func count(for reason: String) -> Int { counts[reason] ?? 0 }
    var totalHolds: Int { counts.values.reduce(0, +) }

    var mode: Mode {
        guard isActive else { return .off }
        let idle = UIApplication.shared.isIdleTimerDisabled
        let silent = background?.isSilentAudioPlaying ?? false
        switch (idle, silent) {
        case (true, true): return .dual
        case (true, false): return .idleTimerOnly
        case (false, true): return .silentBackgroundOnly
        case (false, false): return .off
        }
    }

    var statusLine: String {
        guard isActive else { return "keep-awake mati" }
        let reasons = activeReasons
            .map { "\($0) x\(count(for: $0))" }
            .joined(separator: ", ")
        return "keep-awake \(mode.rawValue): \(reasons)"
    }

    // MARK: Attach layanan latar

    /// Pasang layanan silent-background. Bila layanan lama masih
    /// memegang alasan aktif, alasan itu dilepas dari yang lama dan
    /// dipasang ke yang baru agar tidak ada audio yatim.
    func attach(background newBackground: BackgroundKeepAliveService) {
        guard background !== newBackground else { return }
        if let old = background {
            for reason in counts.keys { old.release(reason: reason) }
        }
        background = newBackground
        for reason in counts.keys { newBackground.acquire(reason: reason) }
        if isActive { applyIdleTimer() }
    }

    /// Lepas layanan latar tanpa melepas alasan (mode layar saja).
    func detachBackground() {
        if let old = background {
            for reason in counts.keys { old.release(reason: reason) }
        }
        background = nil
    }

    var hasBackgroundService: Bool { background != nil }

    // MARK: Acquire / release

    /// Pegang keep-awake untuk satu alasan. Aman dipanggil berulang
    /// dengan alasan sama (ref-count); layanan latar hanya di-acquire
    /// pada transisi 0 -> 1 karena ia sendiri berbasis Set.
    func acquire(reason: String) { _ = acquireToken(reason: reason, timed: false) }
    // RONDE44_KEEPALIVE_GENERATION: expiration async tidak menyapu
    // acquire yang masuk sesudah handler expiration terpasang.
    private var acquireGeneration44 = 0
    @discardableResult
    func acquireToken(reason: String, timed: Bool = false) -> UUID {
        // RONDE138_BG_RESTORE_GATE: acquire di tengah restore
        // tidak mendaftar hold; token asing dikembalikan agar
        // release(token:) pemanggil menjadi no-op jujur.
        guard !Self.restoreBlocked138 else { return UUID() }
        acquireGeneration44 += 1
        let key = normalize(reason)
        let wasEmpty = counts.isEmpty && idleOnlyCounts.isEmpty
        if wasEmpty {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        let previous = counts[key] ?? 0
        counts[key] = previous + 1
        if previous == 0 { background?.acquire(reason: key) }
        let token = UUID()
        holds.append((id: token, reason: key, timed: timed))
        applyIdleTimer()
        // RONDE52_EXPIRATION_KEEPS_HOLD: acquire baru sesudah
        // expiration memasang jembatan lagi walau hold lama ada.
        if backgroundTaskID == .invalid { beginBackgroundTask() }
        lastChangeAt = Date()
        return token
    }
    /// Lepas hold persis token ini (jalur timeout/withKeepAwake).
    func release(token: UUID) {
        guard let idx = holds.firstIndex(where: { $0.id == token }) else { return }
        let hold = holds.remove(at: idx)
        timeoutTasks.removeValue(forKey: token)?.cancel()
        decrement(reason: hold.reason)
    }
    private func decrement(reason key: String) {
        guard let current = counts[key], current > 0 else { return }
        if current == 1 {
            counts.removeValue(forKey: key)
            background?.release(reason: key)
        } else {
            counts[key] = current - 1
        }
        lastReleaseReason = key
        lastChangeAt = Date()
        if counts.isEmpty {
            if idleOnlyCounts.isEmpty { restoreIdleTimer() }
            endBackgroundTask()
        }
    }

    /// Acquire dengan batas waktu: alasan dilepas otomatis setelah
    /// `seconds` kecuali sudah dilepas manual lebih dulu. Melindungi
    /// dari tugas yang lupa release dan menguras baterai semalaman.
    func acquire(reason: String, timeout seconds: TimeInterval) {
        // ronde31: validasi+clamp 1..14400 SEBELUM acquire; 0/negatif/
        // NaN -> 1 dtk, inf/berlebih -> 14400, tak ada hold bocor/crash.
        let clamped: TimeInterval = seconds.isFinite ? min(14_400, max(1, seconds)) : (seconds > 0 ? 14_400 : 1)
        // RONDE138_BG_RESTORE_GATE: tanpa hold terdaftar tidak
        // ada timeout yang perlu dipasang.
        guard !Self.restoreBlocked138 else { return }
        let token = acquireToken(reason: reason, timed: true)
        timeoutTasks[token] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.release(token: token)
        }
    }

    /// Lepas satu pegangan alasan. Melepas alasan yang tidak dipegang
    /// adalah no-op (bukan crash, bukan negatif).
    func release(reason: String) {
        let key = normalize(reason)
        // RONDE138_BG_RESTORE_GATE: release selalu bebas,
        // membayar utang pra-restore dulu.
        if let debt = staleReleaseDebt138[key], debt > 0 {
            staleReleaseDebt138[key] = debt <= 1 ? nil : debt - 1
            return
        }
        guard counts[key] != nil else { return }
        // ronde31: lepas hold tanpa-timeout dulu agar hold ber-timeout
        // campuran tetap punya batasnya; bila semua timed, tertua lepas.
        let idx = holds.firstIndex(where: { $0.reason == key && !$0.timed })
            ?? holds.firstIndex(where: { $0.reason == key })
        if let idx {
            release(token: holds[idx].id)
        } else {
            decrement(reason: key)
        }
    }

    /// Lepas SEMUA alasan sekaligus: idle timer dipulihkan, silent
    /// audio berhenti, background task diakhiri, timeout dibatalkan.
    /// Idempoten — aman dipanggil dari jalur error mana pun.
    func releaseAll() {
        // RONDE52_RELEASEALL_NOOP: tidak aktif = no-op penuh; jangan
        // restoreIdleTimer menimpa pemilik idle timer lain.
        guard isActive || backgroundTaskID != .invalid else { return }
        // RONDE138_BG_RESTORE_GATE: releaseAll (memori/terminate)
        // juga mencatat utang agar finish lama sesudahnya tidak
        // mencuri hold baru beralasan sama.
        for (key, count) in counts {
            staleReleaseDebt138[key, default: 0] += count
        }
        for reason in counts.keys { background?.release(reason: reason) }
        counts.removeAll()
        holds.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        // RONDE53_IDLE_ONLY: releaseAll tidak mencuri pegangan
        // idle-only pemilik lain yang flag-nya masih terpasang.
        if idleOnlyCounts.isEmpty { restoreIdleTimer() } else { applyIdleTimer() }
        endBackgroundTask()
        lastReleaseReason = "semua"
        lastChangeAt = Date()
    }

    /// Jalankan kerja async dengan keep-awake terjamin lepas di semua
    /// jalur keluar: selesai normal, throw, maupun pembatalan task.
    func withKeepAwake<T>(reason: String,
                          _ work: () async throws -> T) async rethrows -> T {
        let token = acquireToken(reason: reason)
        defer { release(token: token) }
        return try await work()
    }

    /// Varian sinkron dari `withKeepAwake`.
    func withKeepAwakeSync<T>(reason: String,
                              _ work: () throws -> T) rethrows -> T {
        let token = acquireToken(reason: reason)
        defer { release(token: token) }
        return try work()
    }

    // MARK: Idle timer

    private func applyIdleTimer() {
        if isActive || !idleOnlyCounts.isEmpty {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    /// RONDE53_IDLE_ONLY: acquire/release idle timer tanpa silent
    /// audio/background task, untuk browser dan server MCP.
    func acquireIdleOnly(reason: String) {
        let key = normalize(reason)
        if counts.isEmpty && idleOnlyCounts.isEmpty {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        idleOnlyCounts[key, default: 0] += 1
        applyIdleTimer()
    }

    func releaseIdleOnly(reason: String) {
        let key = normalize(reason)
        guard let current = idleOnlyCounts[key] else { return }
        if current == 1 {
            idleOnlyCounts.removeValue(forKey: key)
        } else {
            idleOnlyCounts[key] = current - 1
        }
        if counts.isEmpty && idleOnlyCounts.isEmpty {
            restoreIdleTimer()
        }
    }

    private func restoreIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
    }

    // MARK: Background task jembatan

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        let generation44 = acquireGeneration44
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "bays.keepawake"
        ) { [weak self] in
            // Kontrak UIKit: endBackgroundTask wajib SINKRON sebelum
            // expiration handler kembali, kalau tidak watchdog membunuh
            // proses (0x8badf00d). Pembersihan state menyusul di MainActor.
            if let self, self.backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                self.backgroundTaskID = .invalid
            }
            // RONDE52_EXPIRATION_KEEPS_HOLD: hold/silent audio/idle
            // timer TIDAK dilepas di sini. Jembatan baru dipasang
            // pada acquire berikutnya atau transisi latar berikutnya
            // (didEnterBackground); memperbarui bg-task berulang di
            // latar tidak dilakukan. generation44 dipertahankan
            // sebagai penanda acquire sesudah handler terpasang.
            _ = generation44
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: Siklus hidup aplikasi

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name,
                     _ handler: @escaping @MainActor () -> Void) {
            let token = center.addObserver(forName: name, object: nil,
                                           queue: .main) { _ in
                Task { @MainActor in handler() }
            }
            observers.append(token)
        }
        // Masuk latar: idle timer tidak relevan, silent audio yang
        // bekerja. Pastikan background task jembatan masih terpasang.
        observe(UIApplication.didEnterBackgroundNotification) { [weak self] in
            guard let self, self.isActive else { return }
            self.beginBackgroundTask()
            self.background?.handleSceneDidEnterBackground()
        }
        // Kembali ke depan: tegakkan lagi idle timer bila masih aktif
        // (iOS bisa meresetnya selama di latar).
        observe(UIApplication.didBecomeActiveNotification) { [weak self] in
            self?.applyIdleTimer()
        }
        // Peringatan memori: jangan jadi penyebab aplikasi dibunuh;
        // keep-awake dilepas, tugas boleh acquire lagi bila selamat.
        observe(UIApplication.didReceiveMemoryWarningNotification) { [weak self] in
            self?.releaseAll()
        }
        // Proses akan mati: jalur pelepasan terakhir.
        observe(UIApplication.willTerminateNotification) { [weak self] in
            self?.releaseAll()
        }
    }

    private func normalize(_ reason: String) -> String {
        let trimmed = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        return trimmed.isEmpty ? "tugas agent" : trimmed
    }
}
