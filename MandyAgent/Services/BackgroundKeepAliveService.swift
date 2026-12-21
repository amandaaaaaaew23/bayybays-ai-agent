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

    // RONDE46_KEEPALIVE_REFCOUNT: hitungan per nama sungguhan
    // (acquire ganda reason sama butuh release ganda); maks 256 nama
    // unik terlacak, selebihnya bucket overflow anonim.
    private var reasonCounts: [String: Int] = [:]
    private var overflowReasonCount = 0
    var activeReasons: Set<String> {
        var reasons = Set(reasonCounts.keys)
        if overflowReasonCount > 0 { reasons.insert("__overflow__") }
        return reasons
    }
    private(set) var isSilentAudioPlaying = false
    private(set) var lastBackgroundWake: Date?
    private(set) var lastWakeKind: BackgroundWakeKind?
    private var silentPlayer: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?
    private var mediaResetObserver97: NSObjectProtocol? // RONDE97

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
        let reasons60 = activeReasons.sorted().joined(separator: ", ")
        // RONDE60_KEEPALIVE_STATUS_HONEST: "Aktif" hanya bila audio
        // senyap benar-benar jalan; toggle mati/arbiter dipegang
        // voice/play() gagal = Terbatas, bukan sukses palsu.
        if silentAudioEnabled && isSilentAudioPlaying {
            return "Aktif: " + reasons60
        }
        return "Terbatas: audio senyap tidak jalan (" + reasons60 + ")"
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
        // RONDE46_KEEPALIVE_REFCOUNT
        let key = Self.normalizedReason(reason)
        if key != "__overflow__",
           reasonCounts[key] != nil || reasonCounts.count < 256 {
            reasonCounts[key, default: 0] += 1
        } else {
            overflowReasonCount += 1
        }
        refreshAudioState()
    }

    func release(reason: String) {
        // RONDE64_KEEPALIVE_OVERFLOW_RELEASE: reason ke-257+ masuk
        // bucket overflow anonim saat acquire, jadi release nama
        // aslinya wajib mengurangi bucket itu; dulu hanya release
        // literal "__overflow__" yang mengurangi, sehingga sekali
        // overflow activeReasons tidak pernah kosong (audio senyap
        // menyala permanen). Model refcount berbasis pasangan
        // acquire/release yang jujur, sama seperti nama terdaftar.
        let key = Self.normalizedReason(reason)
        if let count = reasonCounts[key] {
            if count <= 1 { reasonCounts[key] = nil }
            else { reasonCounts[key] = count - 1 }
        } else if overflowReasonCount > 0 {
            overflowReasonCount -= 1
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
        // RONDE101_CLAIM_GATE: false = keepAlive teratas tetapi
        // kategori gagal diterapkan; jangan play senyap palsu.
        // Owner tetap tercatat agar refresh berikutnya retry.
        guard AudioSessionArbiter.shared.claim(.keepAlive) else {
            isSilentAudioPlaying = false
            return
        }
        // Pemilik lebih tinggi (voiceCall/dikte/TTS) sedang memegang
        // kategori: jangan timpa, jangan main; pemulihan arbiter akan
        // memanggil refreshAudioState saat giliran keepAlive kembali.
        guard AudioSessionArbiter.shared.topOwner == .keepAlive else {
            silentPlayer?.pause()
            isSilentAudioPlaying = false
            return
        }
        // RONDE97_KEEPALIVE_MEDIA_RESET: observer dipasang sebelum
        // percobaan play pertama, agar kegagalan pertama pun punya
        // jalur pemulihan interupsi/media-reset.
        observeInterruptions()
        do {
            if silentPlayer == nil {
                silentPlayer = try Self.makeSilentPlayer97()
            }
            // RONDE54_AUDIO_INVALIDATE: hasil play() dicek; gagal =
            // invalidasi + claim ulang + satu retry, bukan status
            // "Aktif" palsu sementara audio senyap mati.
            // RONDE97: retry memakai player BARU — player lama bisa
            // invalid permanen sesudah media server reset, play()
            // ulang pada objek yang sama tidak pernah pulih.
            if silentPlayer?.play() != true {
                AudioSessionArbiter.shared.invalidateApplied54()
                // RONDE101_CLAIM_GATE: retry hanya bila claim ulang
                // sukses; gagal = player lama dibiarkan, status jujur.
                if AudioSessionArbiter.shared.claim(.keepAlive),
                   AudioSessionArbiter.shared.topOwner == .keepAlive {
                    silentPlayer?.stop()
                    silentPlayer = try Self.makeSilentPlayer97()
                    _ = silentPlayer?.play()
                }
            }
            isSilentAudioPlaying = silentPlayer?.isPlaying ?? false
        } catch {
            isSilentAudioPlaying = false
        }
    }

    /// RONDE97: player senyap terkonfigurasi, dibuat ulang tiap
    /// pemulihan media-reset/retry play gagal.
    private static func makeSilentPlayer97() throws -> AVAudioPlayer {
        let player = try AVAudioPlayer(data: silentWAVData())
        player.numberOfLoops = -1
        player.volume = 0
        player.prepareToPlay()
        return player
    }

    private func stopSilentAudio() {
        silentPlayer?.stop()
        isSilentAudioPlaying = false
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if let obs = mediaResetObserver97 { // RONDE97
            NotificationCenter.default.removeObserver(obs)
            mediaResetObserver97 = nil
        }
        // Release hanya melepas claim keepAlive; arbiter menonaktifkan
        // sesi hanya bila tidak ada pemilik lain (dulu setActive(false)
        // sepihak mematikan sesi panggilan suara).
        AudioSessionArbiter.shared.release(.keepAlive)
    }

    private func observeInterruptions() {
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let self else { return }
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
                if type == .began {
                    // RONDE97: sistem menghentikan player; flag wajib
                    // turun sekarang agar status jujur "Terbatas",
                    // bukan "Aktif" selama interupsi berlangsung.
                    Task { @MainActor in
                        self.isSilentAudioPlaying =
                            self.silentPlayer?.isPlaying ?? false
                    }
                } else if type == .ended {
                    Task { @MainActor in self.refreshAudioState() }
                }
            }
        }
        // RONDE97_KEEPALIVE_MEDIA_RESET: media server reset mematikan
        // player senyap tanpa interupsi berakhir; dulu tidak ada
        // observer di layanan ini (SpeechService/VoiceCallEngine/
        // arbiter punya), jadi penjaga latar mati diam-diam dan
        // status tetap mengaku "Aktif" dari flag basi. Player lama
        // dibuang, applied arbiter digugurkan eksplisit (tidak
        // bergantung urutan observer), lalu refresh memulai ulang
        // bila alasan masih aktif / melepas claim bila sudah kosong.
        if mediaResetObserver97 == nil {
            mediaResetObserver97 = NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.silentPlayer?.stop()
                    self.silentPlayer = nil
                    self.isSilentAudioPlaying = false
                    AudioSessionArbiter.shared.invalidateApplied54()
                    self.refreshAudioState()
                }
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
///
/// RONDE47_LA_SERIAL: semua operasi ActivityKit (update/end/orphan)
/// lewat rantai opChain berurutan + token generasi, bukan Task lepas
/// yang balapan (update basi bisa mendarat sesudah end "Selesai").
/// Handle activity yang sedang dismissal 20 dtk disimpan di
/// endingActivity agar start berikutnya bisa meng-immediate-dismiss
/// (dulu handle dibuang = duplikat "Selesai"+berjalan sampai 20 dtk).
/// Throttle 1 dtk kini trailing: update yang kena throttle disimpan
/// pending dan di-flush sesudah jendela, bukan dibuang (status tool
/// lama membeku di Dynamic Island).
@Observable
@MainActor
final class LiveActivityManager {
    private(set) var isActivityRunning = false
    private(set) var authorizationLabel = "Belum dicek"
    private var didReconcileOrphans = false // RONDE37_LA_ORPHAN_RECONCILE
    private var startedAt: Date?
    private var lastUpdateAt: Date = .distantPast
    private var lastStep = 0
    private var lastTotalSteps = 0
    private var generation = 0 // RONDE47_LA_SERIAL
    private var opChain: Task<Void, Never>? // RONDE47_LA_SERIAL
    private var pendingUpdate: (status: String, step: Int, totalSteps: Int)?
    private var trailingTask: Task<Void, Never>?
    #if canImport(ActivityKit)
    private var activity: Activity<BaysActivityAttributes>?
    private var endingActivity: Activity<BaysActivityAttributes>? // RONDE47_LA_SERIAL
    #endif

    /// RONDE47_LA_SERIAL: enqueue sesudah operasi sebelumnya selesai.
    private func enqueue(_ op: @escaping () async -> Void) {
        let prev = opChain
        opChain = Task { await prev?.value; await op() }
    }

    func refreshAuthorization() {
        #if canImport(ActivityKit)
        authorizationLabel = ActivityAuthorizationInfo().areActivitiesEnabled
            ? "Diizinkan iOS" : "Dimatikan di Pengaturan iOS > bays.Ai > Live Activities"
        #else
        authorizationLabel = "Tidak tersedia"
        #endif
    }

    /// RONDE37_LA_ORPHAN_RECONCILE: activity dari proses sebelumnya
    /// yatim (tugasnya mati bersama proses lama, handle in-memory
    /// hilang, timer widget terus menghitung seolah jalan). Dipanggil
    /// sekali dari init app sebelum start() mana pun mungkin, jadi
    /// setiap entri .activities pasti milik proses lama; activity sah
    /// sesi ini tidak tersentuh. Sengaja TANPA gate toggle/izin:
    /// orphan harus hilang justru saat fitur dimatikan. Adopt
    /// ditolak: menampilkan tugas palsu yang tidak berjalan.
    func reconcileOrphansOnLaunch() {
        #if canImport(ActivityKit)
        guard !didReconcileOrphans else { return }
        didReconcileOrphans = true
        let currentID = activity?.id
        for orphan in Activity<BaysActivityAttributes>.activities
        where orphan.id != currentID {
            let state = BaysActivityAttributes.ContentState(
                status: "Terputus — aplikasi dimulai ulang",
                step: 0, totalSteps: 0, startedAt: Date(),
                isFinished: true, isError: true)
            enqueue { await orphan.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .immediate) }
        }
        #endif
    }

    func start(taskTitle: String, modelLabel: String, enabled: Bool) {
        refreshAuthorization()
        // RONDE47_LA_SERIAL: activity lama (berjalan maupun sedang
        // dismissal "Selesai") di-immediate-dismiss SEBELUM guard
        // izin/toggle, agar izin dicabut tidak meninggalkan yatim.
        end(finishedStatus: nil, isError: false, immediate: true)
        generation += 1
        guard enabled else { return }
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            startedAt = nil
            return
        }
        let title = PersistenceStore.capUTF8(
            taskTitle.trimmingCharacters(in: .whitespacesAndNewlines), maxBytes: 120)
        let attrs = BaysActivityAttributes(
            taskTitle: title.isEmpty ? "Tugas bays.Ai" : title,
            modelLabel: PersistenceStore.capUTF8(modelLabel, maxBytes: 64))
        let now = Date()
        startedAt = now
        lastStep = 0
        lastTotalSteps = 0
        let state = BaysActivityAttributes.ContentState(
            status: "Menalar…", step: 0, totalSteps: 0,
            startedAt: now, isFinished: false, isError: false)
        do {
            // RONDE47_LA_STALE: staleDate 15 mnt (dulu 1 jam) dan
            // widget menampilkan isStale; tugas sah ter-refresh tiap
            // update, yatim cepat terlihat terputus.
            activity = try Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: now.addingTimeInterval(900)),
                pushType: nil)
            isActivityRunning = activity != nil
            lastUpdateAt = now
        } catch {
            activity = nil
            isActivityRunning = false
            authorizationLabel = "Gagal mulai: \(error.localizedDescription)"
            // RONDE48_LA_RETRY: satu retry 3 dtk untuk kegagalan
            // transien (activity lama masih dismissal async lewat
            // opChain saat request sinkron ini jalan; tanpa retry
            // satu kegagalan mematikan Live Activity sepanjang
            // tugas karena update() guard activity nil). Digerbang
            // token generasi: tugas selesai/toggle off/run baru =
            // retry gugur. Sengaja tanpa mencocokkan case error
            // ActivityKit (nama case berisiko beda antar SDK);
            // izin+toggle dicek ulang, kegagalan kedua diam.
            // startedAt dipulihkan ke now asli agar timer jujur;
            // bila retry gugur, end()/start() berikutnya yang
            // mengurus startedAt.
            let gen = generation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, self.generation == gen,
                      self.activity == nil,
                      UserDefaults.standard.object(
                        forKey: "bg_live_activity_enabled") as? Bool ?? true,
                      ActivityAuthorizationInfo().areActivitiesEnabled
                else { return }
                if let retried = try? Activity.request(
                    attributes: attrs,
                    content: ActivityContent(
                        state: state,
                        staleDate: Date().addingTimeInterval(900)),
                    pushType: nil) {
                    self.activity = retried
                    self.startedAt = now
                    self.isActivityRunning = true
                    self.lastUpdateAt = Date()
                }
            }
        }
        #endif
    }

    func update(status: String, step: Int, totalSteps: Int) {
        // RONDE44_LA_TOGGLE_OFF: toggle dimatikan di tengah tugas =
        // activity diakhiri sekarang, bukan terus ter-update.
        guard UserDefaults.standard.object(forKey: "bg_live_activity_enabled") as? Bool ?? true else {
            end(finishedStatus: nil, isError: false, immediate: true)
            return
        }
        #if canImport(ActivityKit)
        guard let activity, startedAt != nil else { return }
        // RONDE47_LA_STATE: user/sistem mengakhiri activity di tengah
        // tugas = flag jujur mati, jangan kirim update ke activity mati.
        guard activity.activityState == .active else {
            self.activity = nil
            startedAt = nil
            isActivityRunning = false
            pendingUpdate = nil
            trailingTask?.cancel()
            trailingTask = nil
            return
        }
        // Batasi update maks 1x per detik agar tidak membebani sistem.
        // RONDE47_LA_TRAILING: yang kena throttle disimpan pending +
        // satu trailing flush, bukan dibuang.
        let elapsed = Date().timeIntervalSince(lastUpdateAt)
        if elapsed < 1 {
            pendingUpdate = (status, step, totalSteps)
            if trailingTask == nil {
                let gen = generation
                let wait = UInt64(max(0.05, 1.05 - elapsed) * 1_000_000_000)
                trailingTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: wait)
                    guard let self, !Task.isCancelled,
                          self.generation == gen,
                          let pending = self.pendingUpdate else { return }
                    self.pendingUpdate = nil
                    self.trailingTask = nil
                    self.sendUpdate(status: pending.status,
                                    step: pending.step,
                                    totalSteps: pending.totalSteps)
                }
            }
            return
        }
        pendingUpdate = nil
        sendUpdate(status: status, step: step, totalSteps: totalSteps)
        #endif
    }

    private func sendUpdate(status: String, step: Int, totalSteps: Int) {
        #if canImport(ActivityKit)
        guard let activity, let startedAt else { return }
        lastUpdateAt = Date()
        // Ronde 18: clamp langkah + cap byte status (payload ActivityKit
        // maks 4KB; emoji multi-byte tidak boleh membuat update ditolak).
        let clampedTotal = min(max(totalSteps, 0), 1_000)
        let clampedStep = min(max(step, 0), clampedTotal)
        lastStep = clampedStep
        lastTotalSteps = clampedTotal
        let state = BaysActivityAttributes.ContentState(
            status: PersistenceStore.capUTF8(status, maxBytes: 160),
            step: clampedStep, totalSteps: clampedTotal,
            startedAt: startedAt, isFinished: false, isError: false)
        let gen = generation
        enqueue { [weak self] in
            // RONDE47_LA_SERIAL: update generasi lama (run sudah
            // end/start lagi) gugur saat gilirannya tiba.
            guard self?.generation == gen else { return }
            await activity.update(ActivityContent(
                state: state, staleDate: Date().addingTimeInterval(900)))
        }
        #endif
    }

    func end(finishedStatus: String?, isError: Bool, immediate: Bool = false) {
        generation += 1 // RONDE47_LA_SERIAL: update antrean lama gugur
        pendingUpdate = nil
        trailingTask?.cancel()
        trailingTask = nil
        #if canImport(ActivityKit)
        let target = activity
        let ending = endingActivity
        activity = nil
        isActivityRunning = false
        let start = startedAt ?? Date()
        startedAt = nil
        if let target {
            // RONDE47_LA_SERIAL: progres terakhir dipertahankan di
            // state selesai (dulu direset 0/0), handle disimpan
            // endingActivity sampai dismissal benar-benar mendarat.
            let state = BaysActivityAttributes.ContentState(
                status: PersistenceStore.capUTF8(finishedStatus ?? "Selesai", maxBytes: 160),
                step: lastStep, totalSteps: lastTotalSteps,
                startedAt: start, isFinished: true, isError: isError)
            let policy: ActivityUIDismissalPolicy = immediate ? .immediate : .after(Date().addingTimeInterval(20))
            endingActivity = target
            enqueue { [weak self] in
                await target.end(ActivityContent(state: state, staleDate: nil),
                                 dismissalPolicy: policy)
                if self?.endingActivity?.id == target.id {
                    self?.endingActivity = nil
                }
            }
        } else if immediate, let ending {
            // RONDE47_LA_SERIAL: "Selesai" yang masih dismissal 20 dtk
            // di-immediate-dismiss saat run berikutnya mulai.
            let state = BaysActivityAttributes.ContentState(
                status: "Selesai", step: lastStep, totalSteps: lastTotalSteps,
                startedAt: start, isFinished: true, isError: isError)
            enqueue { [weak self] in
                await ending.end(ActivityContent(state: state, staleDate: nil),
                                 dismissalPolicy: .immediate)
                if self?.endingActivity?.id == ending.id {
                    self?.endingActivity = nil
                }
            }
        }
        #endif
    }
}
