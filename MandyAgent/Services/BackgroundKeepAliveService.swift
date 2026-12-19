import Foundation
import Observation
import AVFoundation
import UIKit
import UserNotifications
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Jenis bangun BGTask: appRefresh jendela pendek (~30 dtk, kerja ringan
/// saja), processing jendela lebih longgar (backup boleh di sini).
enum BackgroundWakeKind: String, Sendable {
    case appRefresh
    case processing
}

/// Protokol tipis di atas BGTask agar alur wake bisa diuji di
/// emulator/simulator tanpa objek konkret OS (tidak punya init publik).
protocol BackgroundTaskHandle: AnyObject {
    var expirationHandler: (() -> Void)? { get set }
    func setTaskCompleted(success: Bool)
}

#if canImport(BackgroundTasks)
extension BGTask: BackgroundTaskHandle {}
#endif

/// Gerbang tepat-sekali: setTaskCompleted maksimal satu kali walau
/// jalur normal dan expirationHandler balapan.
final class SingleShotTaskGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let finish: @Sendable (Bool) -> Void

    init(_ finish: @escaping @Sendable (Bool) -> Void) { self.finish = finish }

    func complete(success: Bool) {
        lock.lock()
        let shouldFire = !completed
        completed = true
        lock.unlock()
        if shouldFire { finish(success) }
    }
}

/// Menjaga bays.Ai tetap hidup di latar belakang secara sah:
/// 1) Audio senyap volume 0 (mode background "audio") — hanya saat ada alasan
///    aktif (tugas agent jalan / Remote Test nyala), bisa dimatikan user.
/// 2) BGAppRefreshTask + BGProcessingTask terjadwal (mode fetch/processing).
/// 3) beginBackgroundTask saat tugas jalan (di AppStore).
/// Jujur: iOS tetap bisa membunuh aplikasi (memori, force-quit user, baterai).
/// Ini bukan jaminan 24/7, tapi jalur resmi terkuat untuk sideload.
@Observable
@MainActor
final class BackgroundKeepAliveService {
    static let refreshTaskID = "com.bays.ai.refresh"
    static let processingTaskID = "com.bays.ai.processing"

    var keepAliveEnabled: Bool = UserDefaults.standard.object(forKey: "bg_keepalive_enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepAliveEnabled, forKey: "bg_keepalive_enabled"); refreshAudioState() }
    }
    var silentAudioEnabled: Bool = UserDefaults.standard.object(forKey: "bg_silent_audio_enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(silentAudioEnabled, forKey: "bg_silent_audio_enabled"); refreshAudioState() }
    }
    var liveActivityEnabled: Bool = UserDefaults.standard.object(forKey: "bg_live_activity_enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(liveActivityEnabled, forKey: "bg_live_activity_enabled") }
    }
    var notifyOnFinish: Bool = UserDefaults.standard.object(forKey: "bg_notify_finish") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifyOnFinish, forKey: "bg_notify_finish") }
    }

    private(set) var activeReasons: Set<String> = []
    private var overflowReasonCount = 0
    private(set) var isSilentAudioPlaying = false
    private(set) var lastBackgroundWake: Date?
    private(set) var lastWakeKind: BackgroundWakeKind?
    private var silentPlayer: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?

    init() {
        // Ronde 9 (V5): saat voiceCall/dikte/TTS melepas sesi dan
        // keepAlive jadi pemilik teratas lagi, pastikan audio senyap
        // jalan lagi dari keadaan player sebenarnya.
        AudioSessionArbiter.shared.keepAliveRecoveryHandler = { [weak self] in
            self?.refreshAudioState()
        }
    }

    var statusLabel: String {
        if !keepAliveEnabled { return "Mati" }
        if activeReasons.isEmpty { return "Siaga (tidak ada tugas/Remote Test)" }
        return "Aktif: " + activeReasons.sorted().joined(separator: ", ")
    }

    // MARK: - Alasan aktif (ref-count per nama)

    /// Ronde 18 (Carbon): alasan di-cap 64 byte; maks 64 alasan unik,
    /// selebihnya masuk bucket "__overflow__" ber-refcount agar set
    /// terbatas (<=65) tanpa membunuh keep-awake tugas sah ke-65.
    private static func normalizedReason(_ reason: String) -> String {
        let capped = PersistenceStore.capUTF8(
            reason.trimmingCharacters(in: .whitespacesAndNewlines), maxBytes: 64)
        return capped.isEmpty ? "unspecified" : capped
    }

    func acquire(reason: String) {
        let key = Self.normalizedReason(reason)
        if key != "__overflow__", activeReasons.contains(key) {
            refreshAudioState()
            return
        }
        if key == "__overflow__" || activeReasons.count >= 64 {
            overflowReasonCount += 1
            activeReasons.insert("__overflow__")
        } else {
            activeReasons.insert(key)
        }
        refreshAudioState()
    }

    func release(reason: String) {
        let key = Self.normalizedReason(reason)
        if key != "__overflow__", activeReasons.contains(key) {
            activeReasons.remove(key)
        } else if overflowReasonCount > 0 {
            overflowReasonCount -= 1
            if overflowReasonCount == 0 { activeReasons.remove("__overflow__") }
        }
        refreshAudioState()
    }

    // MARK: - Audio senyap

    private func refreshAudioState() {
        let shouldPlay = keepAliveEnabled && silentAudioEnabled && !activeReasons.isEmpty
        if shouldPlay { startSilentAudio() } else { stopSilentAudio() }
    }

    private func startSilentAudio() {
        // Rekonsiliasi dari keadaan player sebenarnya, bukan flag basi:
        // flag bisa tertinggal true sesudah sesi diambil voiceCall.
        isSilentAudioPlaying = silentPlayer?.isPlaying ?? false
        guard !isSilentAudioPlaying else { return }
        AudioSessionArbiter.shared.claim(.keepAlive)
        // Pemilik lebih tinggi (voiceCall/dikte/TTS) sedang memegang
        // kategori: jangan timpa, jangan main; pemulihan arbiter akan
        // memanggil refreshAudioState saat giliran keepAlive kembali.
        guard AudioSessionArbiter.shared.topOwner == .keepAlive else {
            silentPlayer?.pause()
            isSilentAudioPlaying = false
            return
        }
        do {
            if silentPlayer == nil {
                silentPlayer = try AVAudioPlayer(data: Self.silentWAVData())
                silentPlayer?.numberOfLoops = -1
                silentPlayer?.volume = 0
                silentPlayer?.prepareToPlay()
            }
            silentPlayer?.play()
            isSilentAudioPlaying = silentPlayer?.isPlaying ?? false
            observeInterruptions()
        } catch {
            isSilentAudioPlaying = false
        }
    }

    private func stopSilentAudio() {
        silentPlayer?.stop()
        isSilentAudioPlaying = false
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        // Release hanya melepas claim keepAlive; arbiter menonaktifkan
        // sesi hanya bila tidak ada pemilik lain (dulu setActive(false)
        // sepihak mematikan sesi panggilan suara).
        AudioSessionArbiter.shared.release(.keepAlive)
    }

    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            if type == .ended {
                Task { @MainActor in self.refreshAudioState() }
            }
        }
    }

    /// WAV PCM 16-bit mono 8 kHz, 1 detik hening total.
    private static func silentWAVData() -> Data {
        let sampleRate = 8000
        let frames = sampleRate
        let dataBytes = frames * 2
        var d = Data()
        func ascii(_ s: String) { d.append(s.data(using: .ascii)!) }
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        ascii("RIFF"); u32(UInt32(36 + dataBytes)); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        ascii("data"); u32(UInt32(dataBytes))
        d.append(Data(count: dataBytes))
        return d
    }

    // MARK: - BGTaskScheduler

    /// Wajib dipanggil sebelum aplikasi selesai launching (dari init App).
    /// onWake menjalankan kerja nyata dan mengembalikan sukses/gagal jujur;
    /// expirationHandler membatalkan kerja dan menutup task false tepat
    /// sekali (ronde 7: sebelumnya closure kosong + selalu success true).
    static func registerBackgroundTasks(
        onWake: @escaping @Sendable (BackgroundWakeKind) async -> Bool
    ) {
        #if canImport(BackgroundTasks)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskID, using: nil) { task in
            handleWake(task: task, kind: .appRefresh, onWake: onWake)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingTaskID, using: nil) { task in
            handleWake(task: task, kind: .processing, onWake: onWake)
        }
        #endif
    }

    /// Alur wake yang bisa diuji tanpa BGTask konkret milik OS:
    /// jadwalkan ulang dulu, jalankan kerja async yang bisa dibatalkan,
    /// setTaskCompleted tepat sekali — true hanya bila kerja selesai
    /// tanpa batal/gagal, false segera saat kedaluwarsa.
    static func handleWake(
        task: BackgroundTaskHandle,
        kind: BackgroundWakeKind,
        onWake: @escaping @Sendable (BackgroundWakeKind) async -> Bool
    ) {
        scheduleBackgroundTasks()
        let gate = SingleShotTaskGate { ok in task.setTaskCompleted(success: ok) }
        let workTask = Task {
            let ok = await onWake(kind)
            gate.complete(success: ok && !Task.isCancelled)
        }
        task.expirationHandler = {
            workTask.cancel()
            gate.complete(success: false)
        }
    }

    static func scheduleBackgroundTasks() {
        #if canImport(BackgroundTasks)
        let refresh = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)
        let processing = BGProcessingTaskRequest(identifier: processingTaskID)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = false
        processing.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(processing)
        #endif
    }

    func handleSceneDidEnterBackground() {
        Self.scheduleBackgroundTasks()
        refreshAudioState()
    }

    func noteBackgroundWake(kind: BackgroundWakeKind) {
        lastBackgroundWake = Date()
        lastWakeKind = kind
    }

    // MARK: - Notifikasi lokal selesai/gagal

    func notifyTaskFinished(title: String, success: Bool, detail: String) {
        guard notifyOnFinish else { return }
        guard UIApplication.shared.applicationState != .active else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            let content = UNMutableNotificationContent()
            content.title = PersistenceStore.capUTF8(
                success ? "bays.Ai selesai" : "bays.Ai gagal", maxBytes: 120)
            let cappedTitle = PersistenceStore.capUTF8(title, maxBytes: 120)
            let cappedDetail = PersistenceStore.capUTF8(detail, maxBytes: 512)
            content.body = cappedDetail.isEmpty ? cappedTitle : "\(cappedTitle) — \(cappedDetail)"
            content.sound = .default
            let req = UNNotificationRequest(
                identifier: "bays-task-\(UUID().uuidString)", content: content, trigger: nil)
            try? await center.add(req)
        }
    }
}

/// Live Activity Dynamic Island untuk tugas agent yang sedang jalan.
/// Hilang saat tidak ada tugas. Tidak crash bila user menolak izin.
@Observable
@MainActor
final class LiveActivityManager {
    private(set) var isActivityRunning = false
    private(set) var authorizationLabel = "Belum dicek"
    private var startedAt: Date?
    private var lastUpdateAt: Date = .distantPast
    #if canImport(ActivityKit)
    private var activity: Activity<BaysActivityAttributes>?
    #endif

    func refreshAuthorization() {
        #if canImport(ActivityKit)
        authorizationLabel = ActivityAuthorizationInfo().areActivitiesEnabled
            ? "Diizinkan iOS" : "Dimatikan di Pengaturan iOS > bays.Ai > Live Activities"
        #else
        authorizationLabel = "Tidak tersedia"
        #endif
    }

    func start(taskTitle: String, modelLabel: String, enabled: Bool) {
        refreshAuthorization()
        guard enabled else { return }
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        end(finishedStatus: nil, isError: false, immediate: true)
        let title = PersistenceStore.capUTF8(
            taskTitle.trimmingCharacters(in: .whitespacesAndNewlines), maxBytes: 120)
        let attrs = BaysActivityAttributes(
            taskTitle: title.isEmpty ? "Tugas bays.Ai" : title,
            modelLabel: PersistenceStore.capUTF8(modelLabel, maxBytes: 64))
        let now = Date()
        startedAt = now
        let state = BaysActivityAttributes.ContentState(
            status: "Menalar…", step: 0, totalSteps: 0,
            startedAt: now, isFinished: false, isError: false)
        do {
            activity = try Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: now.addingTimeInterval(3600)),
                pushType: nil)
            isActivityRunning = activity != nil
            lastUpdateAt = now
        } catch {
            activity = nil
            isActivityRunning = false
            authorizationLabel = "Gagal mulai: \(error.localizedDescription)"
        }
        #endif
    }

    func update(status: String, step: Int, totalSteps: Int) {
        #if canImport(ActivityKit)
        guard let activity, let startedAt else { return }
        // Batasi update maks 1x per detik agar tidak membebani sistem.
        guard Date().timeIntervalSince(lastUpdateAt) >= 1 else { return }
        lastUpdateAt = Date()
        // Ronde 18: clamp langkah + cap byte status (payload ActivityKit
        // maks 4KB; emoji multi-byte tidak boleh membuat update ditolak).
        let clampedTotal = min(max(totalSteps, 0), 1_000)
        let clampedStep = min(max(step, 0), clampedTotal)
        let state = BaysActivityAttributes.ContentState(
            status: PersistenceStore.capUTF8(status, maxBytes: 160),
            step: clampedStep, totalSteps: clampedTotal,
            startedAt: startedAt, isFinished: false, isError: false)
        Task { await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(3600))) }
        #endif
    }

    func end(finishedStatus: String?, isError: Bool, immediate: Bool = false) {
        #if canImport(ActivityKit)
        guard let activity, let startedAt else { isActivityRunning = false; return }
        let state = BaysActivityAttributes.ContentState(
            status: PersistenceStore.capUTF8(finishedStatus ?? "Selesai", maxBytes: 160),
            step: 0, totalSteps: 0,
            startedAt: startedAt, isFinished: true, isError: isError)
        let policy: ActivityUIDismissalPolicy = immediate ? .immediate : .after(Date().addingTimeInterval(20))
        Task { await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: policy) }
        self.activity = nil
        isActivityRunning = false
        self.startedAt = nil
        #endif
    }
}
