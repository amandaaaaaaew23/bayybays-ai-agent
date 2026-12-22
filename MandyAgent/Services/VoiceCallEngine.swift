import Foundation
import Observation
import AVFoundation
import Speech
import UIKit

/// RONDE46_VOICE_AUTH_TIMEOUT: resume tepat sekali race timeout izin.
private final class VoiceOnceBoolBox: @unchecked Sendable {
    private let lock = NSLock(); private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }; claimed = true; return true
    }
}

struct VoiceTurn: Identifiable, Equatable {
    let id = UUID()
    let timestamp = Date()
    let role: Role
    var text: String
    var modeUsed: String
}

/// Mesin Panggilan Suara Dua Arah v3:
/// - STT On-Device (SFSpeechRecognizer id-ID) + opsi Cloud STT (Groq Whisper / Gemini Audio)
/// - TTS On-Device (AVSpeechSynthesizer suara Indonesia + rate/pitch custom) + opsi Cloud TTS (Gemini / OpenAI)
/// - Barge-in (tap atau suara memutus TTS), auto-endpointing jeda bicara, & audioLevel 60fps untuk lip-sync Avatar.
@Observable
@MainActor
final class VoiceCallEngine: NSObject {
    var isCallActive = false
    var expression: AvatarExpression = .idle
    var audioLevel: Double = 0.0
    var liveTranscript: String = ""
    var assistantLiveText: String = ""
    var statusText: String = "Ketuk Mulai Panggilan"
    var turns: [VoiceTurn] = []
    /// Ronde 27 (klaster D): level privasi sesi terkunci saat startCall;
    /// tidak bisa turun di tengah panggilan (bargeIn/ganti setting/chat
    /// tidak mengubahnya). Hanya startCall berikutnya yang menetapkan ulang.
    private(set) var sessionPrivacyLevel: PrivacyLevel = .publicMode
    /// Ronde 28 (C2): chat asal sesi terkunci saat startCall, sama
    /// seperti privacyLevel. Handler reply/transkrip menerima chatID +
    /// privacyLevel ini eksplisit — AppStore tidak lagi membaca
    /// activeChat yang bisa berpindah di tengah panggilan. Nil hanya
    /// bila pemanggil startCall belum meneruskan chatID (fail-closed:
    /// reply/transkrip tidak diatribusikan ke chat mana pun).
    private(set) var sessionChatID: UUID?
    /// Epoch sesi: naik tiap startCall/endCall. Callback (chunk
    /// streaming, reply, transkrip) dari epoch basi diabaikan.
    private var sessionEpoch = 0
    /// Ronde 29 (C4): epoch start tertunda. Naik di beginStartCall,
    /// endCall, dan onDisappear (lewat endCall); startCall memeriksa
    /// epoch ini sesudah tiap await izin/sesi agar mic tidak menyala
    /// sesudah sheet ditutup/Akhiri saat dialog izin tampil.
    private(set) var voiceSessionEpoch = 0
    private var pendingStartTask: Task<Void, Never>?
    private var pendingStartID = 0
    /// Sheet/tab suara masih tampil (diatur view onAppear/onDisappear).
    private(set) var voiceSheetPresented = false
    /// Mic benar-benar menyala (engine capture berjalan).
    private(set) var micActive = false
    /// Pasangan turn (user+assistant) yang sudah disimpan ke chat, agar
    /// endCall bisa flush sisa sebelum membersihkan sesi Secret.
    private var savedTurnPairCount = 0

    /// Callback ke AppStore: (ucapan, chatID asal, privacyLevel sesi,
    /// onChunk) -> jawaban streaming.
    var askModelStreamHandler: ((String, UUID, PrivacyLevel, @escaping @MainActor (String) -> Void) async -> String)?
    /// Callback menyimpan turn suara: (user, assistant, chatID asal,
    /// privacyLevel sesi).
    var appendTurnToChatHandler: ((String, String, UUID, PrivacyLevel) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var audioEngine: AVAudioEngine?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private var audioPlayer: AVAudioPlayer?

    private var silenceTimerTask: Task<Void, Never>?
    private var asrRotationTask: Task<Void, Never>?
    private var activeTurnTask: Task<Void, Never>?
    private var lipSyncTimerTask: Task<Void, Never>?
    private var thinkingWatchdogTask: Task<Void, Never>? // RONDE36_C1_THINKING_WATCHDOG
    private var listeningHeartbeatTask: Task<Void, Never>? // RONDE36_C2_LISTENING_HEARTBEAT
    private var currentConfig = VoiceCallConfig()
    private var latestSettings = AppSettings()
    private var speechPulseTarget: Double = 0.0
    private var bargeInStreak: Int = 0
    private var isCommittingUtterance = false
    private var isRotatingASRSegment = false
    private var segmentTranscriptPrefix: String = ""
    private var currentSegmentTranscript: String = ""
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var didBecomeActiveObserver: NSObjectProtocol?

    // Ronde 9: generasi anti-callback-basi (V1/V2) + fase interupsi (V3).
    // callGeneration naik tiap start/end/barge-in/interupsi-began;
    // asrGeneration naik tiap beginListeningTurn/stopAudioCapture.
    private var callGeneration = 0
    private var asrGeneration = 0
    private var isStartingCall = false
    /// RONDE110_VOICE_START_EPOCH_OWNER: epoch pemilik start yang
    /// sedang berjalan. Cleanup start (defer/validasi/post-begin)
    /// hanya boleh menyentuh state bila epoch-nya masih pemilik/
    /// terkini; start basi yang bangun sesudah Akhiri + Mulai lagi
    /// (await izin tidak bisa di-cancel) wajib no-op total, bukan
    /// mematikan panggilan baru.
    private var startingEpoch110: Int?
    private var interruptedPhase: AvatarExpression?
    private var currentUtterance: AVSpeechUtterance?
    private var playbackGate: SingleShotPlaybackGate?

    // Buffer PCM 16kHz mono untuk opsi Cloud STT (Groq Whisper / Gemini)
    private let pcmCollector = PCM16MonoCollector()

    override init() {
        super.init()
        synthesizer.delegate = self
        installAudioObservers()
    }

    private func installAudioObservers() {
        let nc = NotificationCenter.default
        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawType = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
            let rawOptions = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                .contains(.shouldResume)
            if AVAudioSession.InterruptionType(rawValue: rawType) == .began {
                Task { @MainActor [weak self] in
                    guard let self, self.isCallActive else { return }
                    // Ronde 9: batalkan turn berjalan agar balasan tidak
                    // diucapkan di tengah interupsi; simpan fase untuk resume.
                    self.interruptedPhase = self.expression
                    self.callGeneration += 1
                    self.activeTurnTask?.cancel()
                    self.activeTurnTask = nil
                    self.statusText = "Audio dijeda sistem (telepon/alarm)…"
                    self.stopAudioCapture()
                    self.stopAllPlayback()
                    self.expression = .idle
                }
            } else if AVAudioSession.InterruptionType(rawValue: rawType) == .ended {
                Task { @MainActor [weak self] in
                    guard let self, self.isCallActive,
                          self.interruptedPhase != nil else { return }
                    self.interruptedPhase = nil
                    if shouldResume {
                        await self.beginListeningTurn()
                    } else {
                        self.statusText = "Audio tidak dilanjutkan sistem. Ketuk avatar untuk mendengarkan lagi."
                    }
                }
            }
        }
        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawReason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
            if reason == .oldDeviceUnavailable || reason == .newDeviceAvailable {
                Task { @MainActor [weak self] in
                    // Format hardware input berubah (HFP 8/16kHz vs 48kHz):
                    // bangun ulang tap dengan format baru, jangan pakai lama.
                    guard let self, self.isCallActive, self.expression == .listening else { return }
                    await self.beginListeningTurn(preserveExistingTranscript: true)
                }
            }
        }
        mediaResetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isCallActive else { return }
                self.callGeneration += 1
                self.activeTurnTask?.cancel()
                self.activeTurnTask = nil
                self.stopAudioCapture()
                self.stopAllPlayback()
                await self.beginListeningTurn()
            }
        }
        didBecomeActiveObserver = nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Cadangan bila interupsi .ended hilang (Siri/telepon):
                guard let self, self.isCallActive,
                      self.interruptedPhase != nil else { return }
                self.interruptedPhase = nil
                await self.beginListeningTurn()
            }
        }
    }

    static func availableVoices(preferredLanguage: String) -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let prefix = String(preferredLanguage.prefix(2)).lowercased()
        let matching = all.filter { $0.language.lowercased().hasPrefix(prefix) }
        let indonesian = all.filter { $0.language.lowercased().hasPrefix("id") }
        var combined: [AVSpeechSynthesisVoice] = []
        var seen = Set<String>()
        for v in indonesian + matching + all {
            if !seen.contains(v.identifier) {
                seen.insert(v.identifier)
                combined.append(v)
            }
            if combined.count >= 30 { break }
        }
        return combined
    }

    // MARK: - Kontrol Siklus Panggilan

    /// RONDE46_VOICE_AUTH_TIMEOUT: nil = timeout 15 dtk.
    private static func withTimeout15(
        _ op: @escaping @Sendable () async -> Bool) async -> Bool? {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool?, Never>) in
            let box = VoiceOnceBoolBox()
            Task { let v = await op(); if box.claim() { cont.resume(returning: v) } }
            Task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if box.claim() { cont.resume(returning: nil) }
            }
        }
    }

    /// Ronde 29 (C4): pintu start dari view — task tertunda disimpan
    /// agar endCall/onDisappear bisa membatalkannya, bukan Task lepas.
    func beginStartCall(settings: AppSettings, chatID: UUID? = nil,
                        privacyLevel: PrivacyLevel) {
        guard !isCallActive, !isStartingCall, pendingStartTask == nil else { return }
        voiceSessionEpoch += 1
        let epoch = voiceSessionEpoch
        pendingStartID += 1
        let startID = pendingStartID
        pendingStartTask = Task { @MainActor [weak self] in
            await self?.startCall(settings: settings, chatID: chatID,
                                  privacyLevel: privacyLevel, epoch: epoch)
            // Hanya bersihkan referensi milik start ini (endCall bisa
            // sudah membatalkan + start baru bisa sudah terdaftar).
            if self?.pendingStartID == startID {
                self?.pendingStartTask = nil
            }
        }
    }

    func setVoiceSheetPresented(_ presented: Bool) {
        voiceSheetPresented = presented
    }

    /// Start tertunda masih sah: epoch cocok, sheet masih tampil,
    /// task belum dibatalkan.
    /// RONDE110_VOICE_START_EPOCH_OWNER: epoch basi (Akhiri/Mulai
    /// baru sudah lewat) = no-op total; cleanup tanpa syarat di
    /// sini dulu mematikan capture/playback/isCallActive panggilan
    /// BARU dan meninggalkan claim .voiceCall zombie (dikte/TTS/
    /// keepAlive terblokir). Cleanup hanya bila epoch ini masih
    /// terkini (sheet tutup/cancel tanpa start pengganti).
    /// RONDE127_VOICE_RESTORE_GATE: sejajar
    /// AppStore.isRestoreActivityBlocked125 (fence Drive +
    /// jurnal bundle), bukan fence saja.
    static var restoreBlocked127: Bool {
        PersistenceStore.isRestoreFenced
            || PersistenceStore.bundleJournalPending
    }

    private func pendingStartStillValid(epoch: Int) -> Bool {
        guard epoch == voiceSessionEpoch else { return false }
        let valid = voiceSheetPresented && !Task.isCancelled
        if !valid {
            stopAudioCapture()
            stopAllPlayback()
            micActive = false
            isCallActive = false
        }
        return valid
    }

    func startCall(settings: AppSettings, chatID: UUID? = nil,
                   privacyLevel: PrivacyLevel) async {
        // RONDE110_VOICE_START_EPOCH_OWNER: start yang pasti ditolak
        // guard tidak boleh menaikkan epoch (membatalkan start sah).
        guard !isCallActive, !isStartingCall, pendingStartTask == nil else { return }
        voiceSessionEpoch += 1
        await startCall(settings: settings, chatID: chatID,
                        privacyLevel: privacyLevel, epoch: voiceSessionEpoch)
    }

    private func startCall(settings: AppSettings, chatID: UUID?,
                           privacyLevel: PrivacyLevel, epoch: Int) async {
        // Ronde 9: tap ganda / start saat dialog izin tampil = 1 sesi saja.
        guard !isCallActive, !isStartingCall, startingEpoch110 == nil else { return }
        isStartingCall = true
        startingEpoch110 = epoch
        // RONDE110_VOICE_START_EPOCH_OWNER: hanya pemilik token yang
        // membersihkan flag. Syarat epoch==terkini dulu membuat
        // isStartingCall zombie bila epoch naik di tengah start
        // tanpa Akhiri; tanpa syarat sama sekali akan membersihkan
        // flag start BARU. Token membedakan keduanya.
        defer {
            if startingEpoch110 == epoch {
                startingEpoch110 = nil
                isStartingCall = false
            }
        }
        guard pendingStartStillValid(epoch: epoch) else { return }
        // RONDE127_VOICE_RESTORE_GATE: panggilan tidak mulai di
        // tengah restore fence/jurnal bundle; sesi akan terikat
        // chat+settings+key pra-restore lalu menyeberang swap
        // (cloud STT/TTS dari latestSettings snapshot, transkrip
        // masuk chat hasil restore ber-ID sama).
        guard !Self.restoreBlocked127 else {
            statusText = "RESTORE_IN_PROGRESS_RONDE127: restore sedang berjalan; panggilan suara tidak dimulai, coba lagi sesudah restore selesai."
            expression = .idle
            return
        }
        latestSettings = settings
        currentConfig = settings.voiceCallConfig
        // Ronde 27+28: kunci chat asal + level privasi + epoch sesi sejak
        // awal; pemanggil wajib meneruskan chat/level chat aktif.
        // Sisa turn belum tersimpan dari chat asal BERBEDA tidak boleh
        // ter-flush ke chat baru: tandai sudah diproses (dibuang
        // atribusinya), bukan dipindah.
        if let previousChatID = sessionChatID, previousChatID != chatID,
           savedTurnPairCount * 2 < turns.count {
            savedTurnPairCount = turns.count / 2
        }
        sessionChatID = chatID
        sessionPrivacyLevel = privacyLevel
        sessionEpoch += 1
        if turns.isEmpty { savedTurnPairCount = 0 }
        // RONDE55_TRANSCRIPT_CLEAR: pertahanan count basi melebihi isi.
        if savedTurnPairCount * 2 > turns.count {
            savedTurnPairCount = turns.count / 2
        }
        let generation = callGeneration

        // Ronde 27 gerbang Secret STT (fail-closed, sebelum mic/izin):
        // tanpa profil cloud STT yang lolos canHandleSecretChat, satu-satunya
        // jalur adalah Apple on-device. Bila tidak didukung, tolak mulai
        // panggilan — 0 audio keluar, tidak ada fallback cloud Apple diam-diam.
        if privacyLevel == .secret, !Self.hasSecretCloudSTTKey(settings: settings, sttMode: currentConfig.sttMode) {
            let lang = currentConfig.language.isEmpty ? "id-ID" : currentConfig.language
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) ?? SFSpeechRecognizer()
            guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
                statusText = "SECRET_VOICE_STT_UNAVAILABLE: mode Secret butuh pengenalan suara on-device bahasa \(lang) atau profil STT cloud yang diizinkan Secret; panggilan tidak dimulai."
                expression = .idle
                return
            }
        }

        // RONDE46_VOICE_AUTH_TIMEOUT: callback izin hilang tidak
        // boleh mengunci tombol Mulai selamanya (pola SpeechService).
        let micOK = await Self.withTimeout15 {
            await AVAudioApplication.requestRecordPermission()
        }
        guard pendingStartStillValid(epoch: epoch) else { return }
        guard let micOK else {
            statusText = "Izin mikrofon tidak merespons. Ketuk Mulai lagi."
            return
        }
        guard micOK else {
            statusText = "Izin mikrofon ditolak. Aktifkan di Pengaturan iOS."
            return
        }
        let speechOK = await Self.withTimeout15 {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
            }
        }
        guard pendingStartStillValid(epoch: epoch) else { return }
        guard let speechOK else {
            statusText = "Izin pengenalan suara tidak merespons. Ketuk Mulai lagi."
            return
        }
        guard speechOK else {
            statusText = "Izin pengenalan suara ditolak. Aktifkan di Pengaturan iOS."
            return
        }
        // Sheet ditutup/Akhiri saat dialog izin tampil: jangan nyalakan mic
        // tanpa UI (endCall menaikkan voiceSessionEpoch + callGeneration).
        guard generation == callGeneration, !isCallActive,
              pendingStartStillValid(epoch: epoch) else { return }
        // RONDE127_VOICE_RESTORE_GATE: fence bisa mulai selama
        // dialog izin tampil; cek ulang sebelum claim/mic.
        guard !Self.restoreBlocked127 else {
            statusText = "RESTORE_IN_PROGRESS_RONDE127: restore mulai selama izin; panggilan suara dibatalkan."
            expression = .idle
            return
        }

        callGeneration += 1
        // RONDE101_CLAIM_GATE: claim jujur ronde54 wajib dihormati;
        // gagal apply (interupsi/aplikasi lain) = batal sebelum
        // aktif, owner dilepas (keepAlive pulih, dikte/TTS bebas),
        // bukan panggilan zombie yang memblokir sesi.
        guard AudioSessionArbiter.shared.claim(.voiceCall) else {
            AudioSessionArbiter.shared.release(.voiceCall)
            expression = .idle
            statusText = "Sesi audio belum tersedia (interupsi/aplikasi lain). Ketuk Mulai lagi."
            return
        }
        isCallActive = true
        startLipSyncTicker()
        await beginListeningTurn()
        // RONDE110_VOICE_START_EPOCH_OWNER: sheet tutup selama
        // beginListeningTurn DAN epoch masih terkini = cleanup +
        // release claim di sini (ronde30-audio-release). Epoch basi
        // berarti endCall/start baru sudah mengurus state-nya
        // sendiri; menyentuh capture/isCallActive/claim di sini
        // membunuh panggilan baru / melepas claim-nya.
        if epoch == voiceSessionEpoch && !voiceSheetPresented {
            stopAudioCapture()
            micActive = false
            isCallActive = false
            lipSyncTimerTask?.cancel()
            lipSyncTimerTask = nil
            AudioSessionArbiter.shared.release(.voiceCall)
        }
    }

    /// Idempoten: aman dipanggil dari Akhiri, Tutup, onDisappear, onDismiss.
    /// Ronde 27: jalur cancel/error yang sama — transkrip disimpan dulu
    /// (bila saveTranscriptToChat), baru sisa sesi dibersihkan.
    func endCall() {
        callGeneration += 1
        // Ronde 28 (C2): invalidasi epoch — callback reply/chunk sesi
        // ini yang datang sesudah Akhiri diabaikan. Flush transkrip di
        // clearSessionRemnants tetap memakai origin terkunci sesi ini.
        sessionEpoch += 1
        // Ronde 29 (C4): naikkan voiceSessionEpoch + batalkan start
        // tertunda + matikan engine TANPA syarat isCallActive, agar
        // Tutup/onDisappear saat dialog izin tampil (panggilan belum
        // aktif) tidak membiarkan mic menyala sesudahnya.
        voiceSessionEpoch += 1
        pendingStartTask?.cancel()
        pendingStartTask = nil
        asrRecoveryTask64?.cancel() // RONDE64_ASR_RECOVERY_TASK
        asrRecoveryTask64 = nil
        asrRecoveryPending53 = false
        isStartingCall = false
        // RONDE110_VOICE_START_EPOCH_OWNER: token pemilik gugur agar
        // start berikutnya bisa jalan; start lama yang bangun nanti
        // bukan pemilik lagi (defer-nya no-op).
        startingEpoch110 = nil
        interruptedPhase = nil
        let wasActive = isCallActive
        isCallActive = false
        silenceTimerTask?.cancel()
        silenceTimerTask = nil
        activeTurnTask?.cancel()
        activeTurnTask = nil
        thinkingWatchdogTask?.cancel()
        thinkingWatchdogTask = nil
        lipSyncTimerTask?.cancel()
        lipSyncTimerTask = nil
        stopAudioCapture()
        stopAllPlayback()
        micActive = false
        expression = .idle
        audioLevel = 0
        if wasActive { statusText = "Panggilan selesai" }
        clearSessionRemnants()
        // RONDE110_VOICE_START_EPOCH_OWNER: release TANPA syarat
        // wasActive. Claim bisa terpegang saat isCallActive sudah
        // false (start basi dulu mematikan flag tanpa release =
        // claim zombie memblokir dikte/TTS/keepAlive selamanya).
        // Release arbiter idempoten dan owner .voiceCall hanya
        // milik engine ini; engine/player sudah berhenti di atas.
        AudioSessionArbiter.shared.release(.voiceCall)
    }

    /// Ronde 27: flush pasangan turn yang belum tersimpan ke chat (sesuai
    /// saveTranscriptToChat), lalu bersihkan sisa sesi. Sesi Secret: turns +
    /// transkrip live/parsial dibuang seluruhnya. Sesi lain: turns dipertahankan
    /// untuk panel transkrip, tetapi buffer PCM audio + parsial selalu dibuang.
    /// Audio panggilan hanya di memori (WAV/PCM), tidak ada file sementara.
    private func clearSessionRemnants() {
        if currentConfig.saveTranscriptToChat, let originChatID = sessionChatID {
            var idx = savedTurnPairCount * 2
            while idx + 1 < turns.count {
                if turns[idx].role == .user, turns[idx + 1].role == .assistant {
                    appendTurnToChatHandler?(turns[idx].text, turns[idx + 1].text,
                                             originChatID, sessionPrivacyLevel)
                    savedTurnPairCount += 1
                }
                idx += 2
            }
        }
        pcmCollector.reset()
        segmentTranscriptPrefix = ""
        currentSegmentTranscript = ""
        liveTranscript = ""
        assistantLiveText = ""
        if sessionPrivacyLevel == .secret {
            turns.removeAll()
            savedTurnPairCount = 0
        }
    }

    /// RONDE55_TRANSCRIPT_CLEAR: tombol Bersih manual wajib reset
    /// savedTurnPairCount bersama turns; count basi membuat pasangan
    /// turn panggilan berikutnya tidak ter-flush ke chat.
    func clearTranscript55() {
        turns.removeAll()
        savedTurnPairCount = 0
        liveTranscript = ""
        assistantLiveText = ""
    }

    /// Barge-in: memutus bicara AI / proses saat ini dan langsung mendengarkan user.
    func bargeIn(settings: AppSettings? = nil) {
        if let settings {
            latestSettings = settings
            currentConfig = settings.voiceCallConfig
        }
        callGeneration += 1
        activeTurnTask?.cancel()
        activeTurnTask = nil
        thinkingWatchdogTask?.cancel()
        thinkingWatchdogTask = nil
        stopAllPlayback()
        assistantLiveText = ""
        guard isCallActive else { return }
        Task { await beginListeningTurn() }
    }

    /// User menekan tombol Kirim Ucapan sekarang tanpa menunggu timer hening.
    func commitUserUtteranceNow() {
        guard expression == .listening, !isCommittingUtterance else { return }
        // RONDE36_C2_LISTENING_HEARTBEAT: tap tanpa ucapan tidak
        // me-restart turn (celah mic mati + status identik membingungkan);
        // beri umpan balik jujur dan tetap mendengarkan.
        let hasText = !liveTranscript
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasCloudAudio = currentConfig.sttMode != "onDevice"
            && pcmCollector.sampleCount > 8000
        guard hasText || hasCloudAudio else {
            statusText = "Belum terdengar ucapan — masih mendengarkan, bicara sekarang."
            audioLevel = 0.35
            return
        }
        Task { await finishListeningAndRespond() }
    }

    // MARK: - Mendengarkan (STT On-Device + Buffer Cloud)

    /// RONDE43_ASR_RECOVERY: recognizer mati/error atau final kosong
    /// tanpa transkrip tidak boleh jadi listening zombie sampai rotasi
    /// 50 dtk. Bangun ulang segmen sesudah jeda 1 dtk (anti loop
    /// rapat), hanya bila generasi ASR masih sama.
    // RONDE53_ASR_RECOVERY_CAP: recognizer rusak persisten tidak
    // boleh churn engine/mic 1x/dtk selamanya; maks 5 recovery
    // beruntun dengan backoff 1/2/4/8/16 dtk, reset saat teks masuk
    // atau turn baru non-preserve (start/barge-in user).
    private var asrRecoveryStreak53 = 0
    private var asrRecoveryPending53 = false
    // RONDE64_ASR_RECOVERY_TASK: task recovery tersimpan agar bisa
    // di-cancel saat panggilan berakhir/turn baru; dulu flag pending
    // terbawa ke sesi berikutnya sampai task lama bangun (<=16 dtk).
    private var asrRecoveryTask64: Task<Void, Never>?
    private var lastASRRecoveryAt53: Date?
    // RONDE53_TRANSCRIPT_CAPS
    private static let maxLiveTranscriptChars53 = 12_000
    private static let maxAssistantChars53 = 20_000
    private static let maxTurns53 = 100

    private func scheduleASRRecovery(generation: Int) {
        guard !asrRecoveryPending53 else { return }
        let now = Date()
        if let last = lastASRRecoveryAt53, now.timeIntervalSince(last) > 60 {
            asrRecoveryStreak53 = 0
        }
        asrRecoveryStreak53 += 1
        lastASRRecoveryAt53 = now
        guard asrRecoveryStreak53 <= 5 else {
            if currentConfig.sttMode != "onDevice" {
                speechTask?.cancel()
                speechTask = nil
                statusText = "Pengenalan on-device gagal berulang — lanjut Cloud STT, ketuk avatar untuk kirim."
            } else {
                stopAudioCapture()
                expression = .idle
                statusText = "Pengenalan suara gagal berulang. Ketuk avatar untuk coba lagi."
            }
            return
        }
        asrRecoveryPending53 = true
        let delay53 = Double(1 << min(asrRecoveryStreak53 - 1, 4))
        asrRecoveryTask64 = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay53 * 1_000_000_000))
            // RONDE64_ASR_RECOVERY_TASK: task ter-cancel tidak boleh
            // menyentuh flag pending milik recovery sesi baru.
            guard let self, !Task.isCancelled else { return }
            self.asrRecoveryPending53 = false
            self.asrRecoveryTask64 = nil
            guard self.isCallActive,
                  self.expression == .listening,
                  generation == self.asrGeneration,
                  !self.isCommittingUtterance,
                  self.liveTranscript.isEmpty else { return }
            await self.beginListeningTurn(preserveExistingTranscript: true)
        }
    }

    private func beginListeningTurn(preserveExistingTranscript: Bool = false) async {
        guard isCallActive else { return }
        stopAllPlayback()
        stopAudioCapture()
        isCommittingUtterance = false
        isRotatingASRSegment = false
        if !preserveExistingTranscript {
            asrRecoveryTask64?.cancel() // RONDE64_ASR_RECOVERY_TASK
            asrRecoveryTask64 = nil
            asrRecoveryPending53 = false
            asrRecoveryStreak53 = 0
            lastASRRecoveryAt53 = nil
            liveTranscript = ""
            segmentTranscriptPrefix = ""
            currentSegmentTranscript = ""
            pcmCollector.reset()
        }

        let lang = currentConfig.language.isEmpty ? "id-ID" : currentConfig.language
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) ?? SFSpeechRecognizer()
        let recognizerReady = recognizer?.isAvailable ?? false
        // Ronde 27: cloud STT Secret hanya bila profil penyedia key lolos
        // canHandleSecretChat (lihat pencari key); selain itu Apple on-device.
        let secretSession = sessionPrivacyLevel == .secret
        let secretCloudSTT = secretSession
            && Self.hasSecretCloudSTTKey(settings: latestSettings, sttMode: currentConfig.sttMode)
        // Pertahanan berlapis (mis. bahasa/mode diganti di tengah panggilan):
        // Secret tanpa cloud lolos + tanpa on-device = akhiri fail-closed,
        // jangan pernah jatuh ke cloud Apple.
        if secretSession, !secretCloudSTT,
           !(recognizerReady && (recognizer?.supportsOnDeviceRecognition ?? false)) {
            endCall()
            statusText = "SECRET_VOICE_STT_UNAVAILABLE: pengenalan suara on-device bahasa \(lang) tidak tersedia; panggilan Secret dihentikan."
            return
        }
        // Ronde 9 (V3): recognizer tidak tersedia + STT on-device =
        // gagal bersih SEBELUM mic menyala (dulu mic zombie "Mendengarkan").
        // Mode cloud STT tetap boleh merekam PCM tanpa recognizer.
        if !recognizerReady && currentConfig.sttMode == "onDevice" {
            expression = .idle
            statusText = "Pengenalan suara bahasa \(lang) tidak tersedia di perangkat ini. Ganti bahasa/mode STT di pengaturan Suara."
            return
        }
        asrGeneration += 1
        let generation = asrGeneration

        do {
            // RONDE101_CLAIM_GATE: sesi gagal diterapkan = jangan
            // nyalakan engine/mic di kategori salah; idle jujur,
            // ketuk avatar mencoba claim ulang.
            guard AudioSessionArbiter.shared.claim(.voiceCall) else {
                micActive = false
                expression = .idle
                statusText = "Sesi audio belum tersedia. Ketuk avatar untuk mendengarkan lagi."
                return
            }

            let engine = AVAudioEngine()
            let input = engine.inputNode
            // Aktifkan hardware echo cancellation (AEC) pada mode .voiceChat
            try? input.setVoiceProcessingEnabled(true)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            let usingOnDeviceASR: Bool
            if secretSession {
                // Ronde 27: Secret tidak pernah memakai cloud Apple, bahkan
                // saat STT cloud lolos — recognizer Apple hanya on-device.
                req.requiresOnDeviceRecognition = true
                usingOnDeviceASR = recognizer?.supportsOnDeviceRecognition ?? false
            } else if let recognizer, recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
                usingOnDeviceASR = true
            } else {
                req.requiresOnDeviceRecognition = false
                usingOnDeviceASR = false
            }

            // Ronde 27: buffer PCM untuk cloud hanya dikumpulkan bila cloud
            // memang akan dipakai; Secret tanpa profil lolos = 0 audio disiapkan keluar.
            let wantPCM = currentConfig.sttMode != "onDevice" && (!secretSession || secretCloudSTT)
            let collectorRef = pcmCollector
            Self.installCaptureTap(
                on: input,
                request: req,
                collectPCM: wantPCM,
                collector: collectorRef
            ) { [weak self] rmsLevel in
                // Generasi ditangkap by-value sebelum tap dipasang;
                // callback RMS basi diabaikan di MainActor (V2).
                Task { @MainActor [weak self] in
                    guard let self, generation == self.asrGeneration else { return }
                    self.handleMicRMS(rmsLevel)
                }
            }

            engine.prepare()
            try engine.start()
            self.micActive = true
            self.audioEngine = engine
            self.speechRequest = req
            self.expression = .listening
            if secretSession && secretCloudSTT {
                self.statusText = "Mendengarkan (Secret — STT cloud profil terizin)…"
            } else if secretSession {
                self.statusText = "Mendengarkan (Secret — on-device)…"
            } else if !recognizerReady {
                self.statusText = "Mendengarkan (Cloud STT — recognizer perangkat tidak tersedia)…"
            } else if currentConfig.sttMode == "onDevice" && !usingOnDeviceASR {
                self.statusText = "Mendengarkan (Cloud Apple — bahasa belum ada on-device)…"
            } else {
                self.statusText = "Mendengarkan… (bicara sekarang)"
            }
            startListeningHeartbeat(generation: generation)

            // Rotasi task ASR otomatis di detik ke-50 agar ucapan > 1 menit tidak diputus limit Apple
            asrRotationTask?.cancel()
            asrRotationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard let self, !Task.isCancelled, self.isCallActive,
                      generation == self.asrGeneration,
                      self.expression == .listening, !self.isCommittingUtterance else { return }
                self.isRotatingASRSegment = true
                if !self.currentSegmentTranscript.isEmpty {
                    // RONDE53_TRANSCRIPT_CAPS: prefix rotasi ter-cap.
                    self.segmentTranscriptPrefix = String((self.segmentTranscriptPrefix.isEmpty
                        ? self.currentSegmentTranscript
                        : (self.segmentTranscriptPrefix + " " + self.currentSegmentTranscript))
                        .prefix(Self.maxLiveTranscriptChars53))
                    self.currentSegmentTranscript = ""
                }
                await self.beginListeningTurn(preserveExistingTranscript: true)
            }

            // Ronde 27: pada Secret + cloud lolos tetapi Apple on-device tidak
            // didukung, task Apple tidak dibuat sama sekali (PCM cloud saja).
            if let recognizer, recognizerReady, !secretSession || usingOnDeviceASR {
                let reqRef = req
                speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                    Task { @MainActor [weak self] in
                        // V2: callback segmen lama (rotasi/barge-in) ditolak
                        // lewat identitas request + generasi ASR.
                        guard let self, self.isCallActive, self.expression == .listening,
                              generation == self.asrGeneration,
                              self.speechRequest === reqRef else { return }
                        if let result {
                            let segText = result.bestTranscription.formattedString
                            self.currentSegmentTranscript = segText
                            let combined: String
                            if self.segmentTranscriptPrefix.isEmpty {
                                combined = segText
                            } else if segText.isEmpty {
                                combined = self.segmentTranscriptPrefix
                            } else {
                                combined = self.segmentTranscriptPrefix + " " + segText
                            }
                            if !combined.isEmpty {
                                self.asrRecoveryStreak53 = 0
                                self.lastASRRecoveryAt53 = nil
                                // RONDE53_TRANSCRIPT_CAPS: cap = commit,
                                // bukan truncate diam-diam.
                                if combined.count >= Self.maxLiveTranscriptChars53
                                    && !self.isCommittingUtterance {
                                    self.liveTranscript = String(
                                        combined.prefix(Self.maxLiveTranscriptChars53))
                                    await self.finishListeningAndRespond()
                                    return
                                }
                                self.liveTranscript = combined
                                self.scheduleAutoEndpointSilence()
                            }
                            if self.isRotatingASRSegment { return }
                            if result.isFinal && !self.isCommittingUtterance && !combined.isEmpty {
                                await self.finishListeningAndRespond()
                            } else if result.isFinal && combined.isEmpty
                                        && !self.isRotatingASRSegment
                                        && !self.isCommittingUtterance {
                                // RONDE43_ASR_RECOVERY
                                self.scheduleASRRecovery(generation: generation)
                            }
                        } else if !self.isRotatingASRSegment && error != nil && !self.liveTranscript.isEmpty && !self.isCommittingUtterance {
                            await self.finishListeningAndRespond()
                        } else if !self.isRotatingASRSegment && error != nil
                                    && self.liveTranscript.isEmpty
                                    && !self.isCommittingUtterance {
                            // RONDE43_ASR_RECOVERY
                            self.scheduleASRRecovery(generation: generation)
                        }
                    }
                }
            }
        } catch {
            // Gagal start tidak boleh meninggalkan engine/sesi bocor.
            stopAudioCapture()
            statusText = "Gagal memulai mikrofon: \(error.localizedDescription). Ketuk Akhiri lalu Mulai lagi."
            expression = .idle
        }
    }

    private func handleMicRMS(_ rms: Double) {
        if expression == .listening {
            let scaled = min(max(rms * 7.5, 0.0), 1.0)
            audioLevel = audioLevel * 0.55 + scaled * 0.45
            if currentConfig.sttMode != "onDevice" && scaled > 0.16 {
                // Di mode Cloud STT, reset timer hening setiap ada energi suara
                scheduleAutoEndpointSilence()
            }
        } else if expression == .speaking && currentConfig.bargeInEnabled {
            // Deteksi suara user keras berturut-turut saat AI sedang bicara (voice barge-in + anti-echo speaker)
            let isBuiltInSpeaker = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
            let threshold = isBuiltInSpeaker ? 0.26 : 0.18
            let requiredStreak = isBuiltInSpeaker ? 9 : 7
            if rms > threshold {
                bargeInStreak += 1
                if bargeInStreak >= requiredStreak {
                    bargeInStreak = 0
                    bargeIn()
                }
            } else {
                bargeInStreak = max(0, bargeInStreak - 1)
            }
        }
    }

    private func scheduleAutoEndpointSilence() {
        silenceTimerTask?.cancel()
        let waitSec = min(max(currentConfig.autoSendSilenceSeconds, 0.8), 4.0)
        silenceTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isCallActive,
                  self.expression == .listening, !self.isCommittingUtterance else { return }
            let hasOnDeviceText = !self.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasCloudAudio = self.currentConfig.sttMode != "onDevice" && self.pcmCollector.sampleCount > 8000
            if hasOnDeviceText || hasCloudAudio {
                await self.finishListeningAndRespond()
            }
        }
    }

    /// RONDE36_C2_LISTENING_HEARTBEAT: tanda hidup listening tiap
    /// 8 dtk selama belum ada transkrip (mic zombie terbedakan dari
    /// sekadar senyap); tidak menimpa status saat ucapan sudah masuk.
    private func startListeningHeartbeat(generation: Int) {
        listeningHeartbeatTask?.cancel()
        listeningHeartbeatTask = Task { @MainActor [weak self] in
            var elapsed = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self, !Task.isCancelled, self.isCallActive,
                      generation == self.asrGeneration,
                      self.expression == .listening,
                      !self.isCommittingUtterance else { return }
                elapsed += 8
                if self.liveTranscript
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.statusText = "Mendengarkan… (\(elapsed)d, belum ada ucapan)"
                }
            }
        }
    }

    private func stopAudioCapture() {
        listeningHeartbeatTask?.cancel()
        listeningHeartbeatTask = nil
        micActive = false
        asrGeneration += 1
        silenceTimerTask?.cancel()
        silenceTimerTask = nil
        asrRotationTask?.cancel()
        asrRotationTask = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        speechRequest?.endAudio()
        speechTask?.cancel()
        audioEngine = nil
        speechRequest = nil
        speechTask = nil
    }

    // MARK: - Proses Transkrip -> Model -> TTS

    private func finishListeningAndRespond() async {
        guard !isCommittingUtterance else { return }
        isCommittingUtterance = true
        let fallbackOnDeviceText = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ronde 30 (B7): tangkap status terpotong sebelum reset turn.
        let cloudTruncated = pcmCollector.cloudTruncated
        let recordedWAV = pcmCollector.buildWAVData()
        stopAudioCapture()

        expression = .thinking
        audioLevel = 0.08
        statusText = "Memproses suara…"

        activeTurnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // RONDE127_VOICE_RESTORE_GATE: fence mulai di tengah
            // ucapan = audio TIDAK dikirim ke cloud STT dan turn
            // tidak diminta ke model/transkrip; dengarkan lagi.
            // Sesi diakhiri purge restore sesudah swap.
            if Self.restoreBlocked127 {
                self.statusText = "Restore berjalan; giliran suara dilewati."
                await self.beginListeningTurn()
                return
            }
            var finalUserText = fallbackOnDeviceText
            var sttLabel = "iOS On-Device"

            if self.currentConfig.sttMode == "groqWhisper", !recordedWAV.isEmpty,
               let groqEndpoint = Self.findGroqVoiceEndpoint(settings: self.latestSettings, privacyLevel: self.sessionPrivacyLevel) {
                self.statusText = "Transkripsi Groq Whisper…"
                if let cloudText = try? await Self.transcribeWithGroqWhisper(wavData: recordedWAV, endpoint: groqEndpoint, privacyLevel: self.sessionPrivacyLevel, language: self.currentConfig.language),
                   !cloudText.isEmpty {
                    // Ronde 30 (B7): audio cloud terpotong cap tidak
                    // menimpa transkrip on-device yang lebih panjang.
                    if cloudTruncated && cloudText.count < fallbackOnDeviceText.count {
                        NSLog("VoiceCallEngine: cloudTruncated, transkrip on-device dipertahankan")
                    } else {
                        finalUserText = cloudText
                        sttLabel = "Groq Whisper"
                    }
                }
            } else if self.currentConfig.sttMode == "geminiAudio", !recordedWAV.isEmpty,
                      let geminiEndpoint = Self.findGeminiVoiceEndpoint(settings: self.latestSettings, privacyLevel: self.sessionPrivacyLevel) {
                self.statusText = "Transkripsi Gemini Audio…"
                if let cloudText = try? await Self.transcribeWithGemini(wavData: recordedWAV, endpoint: geminiEndpoint, privacyLevel: self.sessionPrivacyLevel, language: self.currentConfig.language),
                   !cloudText.isEmpty {
                    // Ronde 30 (B7): sama seperti Groq di atas.
                    if cloudTruncated && cloudText.count < fallbackOnDeviceText.count {
                        NSLog("VoiceCallEngine: cloudTruncated, transkrip on-device dipertahankan")
                    } else {
                        finalUserText = cloudText
                        sttLabel = "Gemini STT"
                    }
                }
            }

            if Task.isCancelled || !self.isCallActive { return }
            finalUserText = String(finalUserText.prefix(Self.maxLiveTranscriptChars53))
            guard !finalUserText.isEmpty else {
                await self.beginListeningTurn()
                return
            }

            self.liveTranscript = finalUserText
            self.turns.append(VoiceTurn(role: .user, text: finalUserText, modeUsed: sttLabel))
            self.statusText = "Berpikir…"
            self.assistantLiveText = ""

            // Ronde 28 (C2): origin + epoch ditangkap untuk turn ini;
            // chunk/reply epoch basi (Akhiri/sesi baru) diabaikan dan
            // tidak pernah ditulis ke chat aktif yang sudah berpindah.
            let epoch = self.sessionEpoch
            let generation = self.callGeneration
            let originChatID = self.sessionChatID
            let originPrivacy = self.sessionPrivacyLevel
            // RONDE36_C1_THINKING_WATCHDOG: thinking tanpa chunk
            // pertama tidak boleh menggantung tanpa batas/status.
            // Elapsed tampil tiap detik, petunjuk batal sesudah 30 dtk,
            // hard-limit mengikuti timeout user di-clamp 60-180 dtk;
            // chunk pertama non-kosong = disarm (stream terbukti hidup).
            self.thinkingWatchdogTask?.cancel()
            let hardLimit = min(max(self.latestSettings.timeoutSeconds, 60), 180)
            self.thinkingWatchdogTask = Task { @MainActor [weak self] in
                var elapsed = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, !Task.isCancelled, self.isCallActive,
                          self.callGeneration == generation,
                          self.expression == .thinking else { return }
                    elapsed += 1
                    if Double(elapsed) >= hardLimit {
                        self.callGeneration += 1
                        self.activeTurnTask?.cancel()
                        self.activeTurnTask = nil
                        self.statusText = "Model tidak merespons \(Int(hardLimit)) dtk — mendengarkan lagi."
                        await self.beginListeningTurn()
                        return
                    }
                    self.statusText = elapsed < 30
                        ? "Berpikir… \(elapsed)d"
                        : "Berpikir… \(elapsed)d (ketuk avatar untuk batal)"
                }
            }
            let reply: String
            if let askHandler = self.askModelStreamHandler, let originChatID {
                reply = await askHandler(finalUserText, originChatID, originPrivacy) { [weak self] partial in
                    guard let self, self.sessionEpoch == epoch,
                          self.callGeneration == generation,
                          self.isCallActive else { return }
                    if !partial.isEmpty {
                        self.thinkingWatchdogTask?.cancel()
                    }
                    self.assistantLiveText = String(partial.prefix(Self.maxAssistantChars53))
                }
            } else if originChatID == nil {
                reply = "VOICE_ORIGIN_CHAT_UNKNOWN: chat asal panggilan tidak diketahui; balasan tidak diminta agar tidak masuk chat yang salah."
            } else {
                reply = "Mesin model belum terhubung."
            }

            self.thinkingWatchdogTask?.cancel()
            if Task.isCancelled || !self.isCallActive
                || self.sessionEpoch != epoch { return }
            // RONDE127_VOICE_RESTORE_GATE: balasan penanda restore
            // (fence mulai di tengah stream) bukan transkrip dan
            // tidak diucapkan cloud TTS, walau fence sudah lepas
            // saat append tiba.
            if reply.hasPrefix("RESTORE_IN_PROGRESS_RONDE") {
                self.statusText = "Restore berjalan; giliran suara dilewati."
                await self.beginListeningTurn()
                return
            }
            let cleanReply = String(reply.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxAssistantChars53))
            self.assistantLiveText = cleanReply
            self.turns.append(VoiceTurn(role: .assistant, text: cleanReply, modeUsed: self.currentConfig.ttsMode))

            if self.currentConfig.saveTranscriptToChat, let originChatID {
                self.appendTurnToChatHandler?(finalUserText, cleanReply,
                                              originChatID, originPrivacy)
                self.savedTurnPairCount += 1
            }
            self.trimTurns53()

            await self.speakReplyAndResumeListening(cleanReply)
        }
    }

    /// RONDE53_TRANSCRIPT_CAPS: trim turns menghormati indeks flush
    /// savedTurnPairCount (array append-only berpasangan).
    private func trimTurns53() {
        guard turns.count > Self.maxTurns53 else { return }
        var drop = turns.count - Self.maxTurns53
        if drop % 2 == 1 { drop += 1 }
        let droppable = currentConfig.saveTranscriptToChat
            ? savedTurnPairCount : drop / 2
        let dropPairs = min(drop / 2, droppable)
        guard dropPairs > 0 else { return }
        turns.removeFirst(dropPairs * 2)
        savedTurnPairCount = max(0, savedTurnPairCount - dropPairs)
    }

    // MARK: - Pembacaan Balasan (Cloud TTS atau AVSpeechSynthesizer) + Barge-In Mic Watch

    private func speakReplyAndResumeListening(_ text: String) async {
        guard isCallActive else { return }
        // RONDE127_VOICE_RESTORE_GATE: fence mulai sebelum TTS =
        // teks tidak dikirim ke cloud TTS ber-key pra-restore.
        if Self.restoreBlocked127 {
            statusText = "Restore berjalan; balasan suara dilewati."
            await beginListeningTurn()
            return
        }
        let generation = callGeneration
        func stillCurrent() -> Bool {
            generation == callGeneration && isCallActive && !Task.isCancelled
        }
        // RONDE61_VOICE_SPEAK_CAP: cap sebelum regex, sama SpeechService.
        let spokenClean = String(text.prefix(20_000))
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " blok kode ", options: .regularExpression)
            .replacingOccurrences(of: "[#*_>`~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spokenClean.isEmpty else {
            await beginListeningTurn()
            return
        }

        expression = .speaking
        statusText = "Berbicara\u{2026} (ketuk avatar untuk memotong)"
        bargeInStreak = 0
        let gate = SingleShotPlaybackGate()
        playbackGate = gate

        // Pasang pemantau mic ringan untuk voice barge-in bila diaktifkan
        if currentConfig.bargeInEnabled {
            startBargeInMicMonitor(generation: generation)
        }

        // RONDE61_CLOUD_TTS_CHUNKS: cloud TTS per chunk 1.500 char
        // berurutan sampai habis (bukan hanya chunk pertama diam-diam).
        // Gagal di tengah: sisa chunk diucapkan on-device di bawah.
        // Batal/barge-in/interupsi = berhenti total, bukan fallback.
        var remaining61 = spokenClean
        let cloudChunks61 = SpeechService.ttsChunks61(spokenClean, maxChars: 1_500)
        var cloudDone61 = 0
        for chunk61 in cloudChunks61 {
            guard stillCurrent() else { return }
            var cloudData: Data?
            do {
                if currentConfig.ttsMode == "geminiTTS",
                   let geminiEndpoint = Self.findGeminiVoiceEndpoint(settings: latestSettings, privacyLevel: sessionPrivacyLevel) {
                    cloudData = try await Self.synthesizeWithGeminiTTS(
                        text: chunk61,
                        endpoint: geminiEndpoint,
                        privacyLevel: sessionPrivacyLevel,
                        voiceName: currentConfig.cloudTTSVoice)
                } else if currentConfig.ttsMode == "openAITTS",
                          let tts = Self.findOpenAICompatTTSEndpoint(settings: latestSettings, privacyLevel: sessionPrivacyLevel) {
                    cloudData = try await Self.synthesizeWithOpenAITTS(
                        text: chunk61,
                        endpoint: tts,
                        privacyLevel: sessionPrivacyLevel,
                        voiceName: currentConfig.cloudTTSVoice)
                } else {
                    break
                }
            } catch is CancellationError {
                return
            } catch {
                cloudData = nil
                let nsError = error as NSError
                if nsError.domain == "bays.voice.tts", stillCurrent() {
                    statusText = "TTS cloud diblokir (\(nsError.localizedDescription)) \u{2014} memakai suara on-device."
                }
            }
            guard stillCurrent() else { return }
            guard let cloudData, playAudioData(cloudData) else { break }
            let chunkGate61 = SingleShotPlaybackGate()
            playbackGate = chunkGate61
            await waitPlaybackGate(chunkGate61, spokenClean: chunk61)
            guard stillCurrent(), expression == .speaking else { return }
            cloudDone61 += 1
        }
        if cloudDone61 > 0 {
            if cloudDone61 >= cloudChunks61.count {
                await beginListeningTurn()
                return
            }
            remaining61 = cloudChunks61.dropFirst(cloudDone61).joined(separator: " ")
        }
        guard stillCurrent() else { return }

        // Default / Fallback: On-Device AVSpeechSynthesizer Bahasa Indonesia
        // RONDE61_TTS_CHUNKS: antrean utterance <=1.000 char.
        // RONDE101_CLAIM_GATE: claim gagal = utterance pasti senyap
        // dan gate menggantung sampai timeout; berhenti jujur.
        guard AudioSessionArbiter.shared.claim(.voiceCall) else {
            stopAudioCapture()
            stopAllPlayback()
            expression = .idle
            statusText = "Sesi audio belum tersedia, balasan tidak diucapkan. Ketuk avatar untuk mendengarkan lagi."
            return
        }
        speechPulseTarget = 0.55
        var lastUtterance61: AVSpeechUtterance?
        for chunk61 in SpeechService.ttsChunks61(remaining61) {
            let utterance = AVSpeechUtterance(string: chunk61)
            if !currentConfig.voiceIdentifier.isEmpty,
               let customVoice = AVSpeechSynthesisVoice(identifier: currentConfig.voiceIdentifier) {
                utterance.voice = customVoice
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: currentConfig.language.isEmpty ? "id-ID" : currentConfig.language)
            }
            utterance.rate = Float(min(max(currentConfig.rate, 0.25), 0.75))
            utterance.pitchMultiplier = Float(min(max(currentConfig.pitch, 0.5), 1.8))
            synthesizer.speak(utterance)
            lastUtterance61 = utterance
        }
        currentUtterance = lastUtterance61
        let finalGate61 = SingleShotPlaybackGate()
        playbackGate = finalGate61
        await waitPlaybackGate(finalGate61, spokenClean: remaining61)
        guard stillCurrent(), expression == .speaking else { return }
        await beginListeningTurn()
    }

    /// Tunggu playback selesai tepat sekali: didFinish/didCancel/error
    /// decode/stop manual menyelesaikan gate; timeout pengaman mencegah
    /// await menggantung bila delegate tidak pernah datang.
    private func waitPlaybackGate(_ gate: SingleShotPlaybackGate, spokenClean: String) async {
        // RONDE61_VOICE_GATE_RATE: timeout diskalakan rate tanpa cap
        // 180 dtk yang memotong balasan sah; selama synthesizer/player
        // masih bicara gate tidak di-resolve (cek ulang tiap 15 dtk).
        let rate61 = min(max(currentConfig.rate, 0.25), 0.75)
        let timeoutSeconds = max(Double(spokenClean.count) / (12.0 * rate61) + 20.0, 20.0)
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            while !Task.isCancelled, let self,
                  self.synthesizer.isSpeaking || (self.audioPlayer?.isPlaying ?? false) {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
            gate.resolve()
        }
        await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            Task { @MainActor in gate.resolve() }
        }
        timeoutTask.cancel()
        if playbackGate === gate { playbackGate = nil }
    }

    private func playAudioData(_ data: Data) -> Bool {
        // RONDE101_CLAIM_GATE: sesi gagal = playback senyap;
        // kembalikan false agar fallback on-device yang menilai.
        guard AudioSessionArbiter.shared.claim(.voiceCall) else { return false }
        do {
            let player = try AVAudioPlayer(data: data)
            player.isMeteringEnabled = true
            player.delegate = self
            player.prepareToPlay()
            guard player.play() else { return false }
            self.audioPlayer = player
            return true
        } catch {
            return false
        }
    }

    private func startBargeInMicMonitor(generation: Int) {
        guard audioEngine == nil else { return }
        // RONDE101_CLAIM_GATE: monitor mic butuh sesi voiceCall
        // yang benar-benar teraplikasi, bukan kategori pemilik lain.
        guard AudioSessionArbiter.shared.claim(.voiceCall) else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        Self.installRMSOnlyTap(on: input) { [weak self] rms in
            Task { @MainActor [weak self] in
                guard let self, generation == self.callGeneration else { return }
                self.handleMicRMS(rms)
            }
        }
        engine.prepare()
        if (try? engine.start()) != nil {
            audioEngine = engine
        }
    }

    private func stopAllPlayback() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        currentUtterance = nil
        audioPlayer?.stop()
        audioPlayer = nil
        speechPulseTarget = 0
        // Stop manual tidak memicu didFinish: selesaikan gate di sini.
        playbackGate?.resolve()
    }

    private func startLipSyncTicker() {
        lipSyncTimerTask?.cancel()
        lipSyncTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000) // ~30Hz update envelope
                guard let self, self.isCallActive else { break }
                if self.expression == .speaking {
                    if let player = self.audioPlayer, player.isPlaying {
                        player.updateMeters()
                        let db = Double(player.averagePower(forChannel: 0)) // -160 ... 0
                        let norm = min(max((db + 45.0) / 42.0, 0.05), 1.0)
                        self.audioLevel = self.audioLevel * 0.4 + norm * 0.6
                    } else if self.synthesizer.isSpeaking {
                        let jitter = Double.random(in: -0.14...0.16)
                        let target = min(max(self.speechPulseTarget + jitter, 0.12), 0.95)
                        self.audioLevel = self.audioLevel * 0.45 + target * 0.55
                        self.speechPulseTarget = max(0.28, self.speechPulseTarget * 0.92)
                    }
                } else if self.expression == .thinking {
                    self.audioLevel = 0.08
                } else if self.expression == .idle {
                    self.audioLevel *= 0.7
                }
            }
        }
    }

    // MARK: - Realtime Audio Tap Helpers (nonisolated demi keamanan thread CoreAudio)

    nonisolated private static func installCaptureTap(
        on input: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest,
        collectPCM: Bool,
        collector: PCM16MonoCollector,
        onRMS: @escaping @Sendable (Double) -> Void
    ) {
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100
        // RONDE46_VOICE_TAP_FORMAT_GUARD: format hardware 0 saat rute
        // bertransisi = NSException installTap; nil = format node.
        let validFormat: AVAudioFormat? =
            (format.sampleRate > 0 && format.channelCount > 0) ? format : nil
        input.installTap(onBus: 0, bufferSize: 1024, format: validFormat) { buffer, _ in
            request.append(buffer)
            let rms = computeRMS(buffer: buffer)
            onRMS(rms)
            if collectPCM {
                collector.appendFloatBuffer(buffer, inputSampleRate: sampleRate)
            }
        }
    }

    nonisolated private static func installRMSOnlyTap(
        on input: AVAudioInputNode,
        onRMS: @escaping @Sendable (Double) -> Void
    ) {
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        // RONDE46_VOICE_TAP_FORMAT_GUARD
        let validFormat: AVAudioFormat? =
            (format.sampleRate > 0 && format.channelCount > 0) ? format : nil
        input.installTap(onBus: 0, bufferSize: 1024, format: validFormat) { buffer, _ in
            onRMS(computeRMS(buffer: buffer))
        }
    }

    nonisolated private static func computeRMS(buffer: AVAudioPCMBuffer) -> Double {
        let len = Int(buffer.frameLength)
        guard len > 0, let channelData = buffer.floatChannelData?[0] else { return 0 }
        var sumSq: Float = 0
        let step = max(len / 256, 1)
        var count = 0
        var idx = 0
        while idx < len {
            let s = channelData[idx]
            sumSq += s * s
            count += 1
            idx += step
        }
        guard count > 0 else { return 0 }
        return Double(sqrt(sumSq / Float(count)))
    }

    // MARK: - Cloud STT / TTS Endpoints (Memakai Key User di Keychain)

    /// Ronde 27 gerbang Secret cloud voice: saat Secret, key hanya boleh
    /// diambil dari profil yang canHandleSecretChat DAN allowSecretMode
    /// (endpoint cloud STT/TTS di bawah tetap publik — Groq/Gemini hardcoded,
    /// OpenAI dari baseURL profil — jadi profil lokal tanpa opt-in Secret
    /// tidak cukup). Publik/personal: perilaku existing, cloud pilihan user.
    private static func secretVoiceAllowed(_ p: ProviderProfile, privacyLevel: PrivacyLevel) -> Bool {
        privacyLevel != .secret || (p.canHandleSecretChat && p.allowSecretMode)
    }

    /// Apakah mode STT terpilih punya profil cloud yang lolos gerbang Secret.
    static func hasSecretCloudSTTKey(settings: AppSettings, sttMode: String) -> Bool {
        switch sttMode {
        case "groqWhisper": return findGroqVoiceEndpoint(settings: settings, privacyLevel: .secret) != nil
        case "geminiAudio": return findGeminiVoiceEndpoint(settings: settings, privacyLevel: .secret) != nil
        default: return false
        }
    }

    // Ronde 29 (C5): host eksak via URLComponents, bukan contains.
    // URL pengecoh evil.tld/?x=googleapis.com host-nya evil.tld dan
    // tidak pernah dianggap Google/Groq/OpenAI. Key+baseURL selalu
    // dari profil yang sama (terikat sesi lewat latestSettings +
    // sessionPrivacyLevel pemanggil); sesi Secret hanya profil
    // canHandleSecretChat (secretVoiceAllowed). URL STT/TTS dibangun
    // relatif profile.baseURL agar proxy sah (LiteLLM/internal)
    // tetap jalan; endpoint resmi hanya muncul bila baseURL profil
    // memang host eksak generativelanguage.googleapis.com /
    // api.groq.com / api.openai.com.
    struct VoiceEndpoint {
        var baseURL: String
        var apiKey: String
        var allowInsecureLocalHTTP: Bool
        var host: String
    }

    private static func exactHost(of baseURL: String) -> String? {
        guard let host = URLComponents(
            string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host
        else { return nil }
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h.isEmpty ? nil : h
    }

    /// Profil -> endpoint tervalidasi ModelEndpointPolicy, atau nil.
    private static func voiceEndpoint(for p: ProviderProfile,
                                      privacyLevel: PrivacyLevel) -> VoiceEndpoint? {
        guard secretVoiceAllowed(p, privacyLevel: privacyLevel),
              let host = exactHost(of: p.baseURL) else { return nil }
        let key = KeychainStore.loadStatus(account: p.keychainAccount).value ?? ""
        guard !key.isEmpty,
              ModelEndpointPolicy.validateBaseURL(
                  p.baseURL, apiKey: key,
                  allowInsecureLocalHTTP: p.allowInsecureLocalHTTP,
                  freeCandidate: false) == nil else { return nil }
        return VoiceEndpoint(baseURL: p.baseURL, apiKey: key,
                             allowInsecureLocalHTTP: p.allowInsecureLocalHTTP,
                             host: host)
    }

    static func findGeminiVoiceEndpoint(settings: AppSettings,
                                        privacyLevel: PrivacyLevel = .publicMode) -> VoiceEndpoint? {
        for p in settings.profiles
        where p.kind == .gemini || exactHost(of: p.baseURL) == "generativelanguage.googleapis.com" {
            if let endpoint = voiceEndpoint(for: p, privacyLevel: privacyLevel) {
                return endpoint
            }
        }
        return nil
    }

    static func findGroqVoiceEndpoint(settings: AppSettings,
                                      privacyLevel: PrivacyLevel = .publicMode) -> VoiceEndpoint? {
        for p in settings.profiles
        where exactHost(of: p.baseURL) == "api.groq.com"
            || p.name.lowercased().contains("groq") {
            if let endpoint = voiceEndpoint(for: p, privacyLevel: privacyLevel) {
                return endpoint
            }
        }
        return nil
    }

    /// Ronde 28 (C3) + 29 (C5): TTS OpenAI-compat dari profil aktif
    /// (proxy sah tetap jalan) kecuali host eksak Groq/OpenRouter;
    /// fallback hanya profil host eksak api.openai.com.
    static func findOpenAICompatTTSEndpoint(settings: AppSettings,
                                            privacyLevel: PrivacyLevel = .publicMode) -> VoiceEndpoint? {
        let active = settings.activeProfile
        if active.kind == .openAI,
           exactHost(of: active.baseURL) != "api.groq.com",
           exactHost(of: active.baseURL) != "openrouter.ai",
           let endpoint = voiceEndpoint(for: active, privacyLevel: privacyLevel) {
            return endpoint
        }
        for p in settings.profiles
        where p.kind == .openAI && exactHost(of: p.baseURL) == "api.openai.com" {
            if let endpoint = voiceEndpoint(for: p, privacyLevel: privacyLevel) {
                return endpoint
            }
        }
        return nil
    }

    /// Validasi endpoint voice sebelum key/audio/teks keluar:
    /// ModelEndpointPolicy yang sama dengan LLMClient + Secret
    /// menolak http non-loopback walau opt-in LAN profil aktif.
    private static func validatedVoiceURL(endpoint: VoiceEndpoint, path: String,
                                          privacyLevel: PrivacyLevel,
                                          plaintextCode: String,
                                          skipDNS: Bool = false) async throws -> URL {
        if let code = ModelEndpointPolicy.validateBaseURL(
            endpoint.baseURL, apiKey: endpoint.apiKey,
            allowInsecureLocalHTTP: endpoint.allowInsecureLocalHTTP,
            freeCandidate: false) {
            throw NSError(domain: "bays.voice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: code])
        }
        let comps = URLComponents(
            string: endpoint.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        if privacyLevel == .secret,
           comps?.scheme?.lowercased() == "http",
           ModelEndpointPolicy.classifyHost(endpoint.host) != .loopback {
            throw NSError(domain: "bays.voice", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: plaintextCode])
        }
        // RONDE33_C14_VOICE_REDIRECT_AND_BUCKET: resolusi endpoint wajib
        // sekelas bucket namanya sebelum key/audio/teks keluar.
        // RONDE59_VOICE_SKIP_DNS: pemanggil yang langsung memakai
        // gate .bucketMatch CappedNetwork pass skipDNS (DNS tunggal,
        // error di-remap voiceNetworkData59); default false menjaga
        // kontrak validator untuk pemanggil lain/masa depan.
        if !skipDNS {
            do {
                try await LocalTools.assertResolvedBucketMatches(host: endpoint.host)
            } catch {
                throw NSError(domain: "bays.voice", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "DNS_BUCKET_MISMATCH: endpoint voice ditolak (RONDE33_C14)."])
            }
        }
        let base = endpoint.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + path),
              exactHost(of: url.absoluteString) == endpoint.host else {
            throw NSError(domain: "bays.voice", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "VOICE_ENDPOINT_URL_INVALID"])
        }
        return url
    }

    /// RONDE59_VOICE_SKIP_DNS: satu-satunya jalur jaringan voice;
    /// kegagalan gate DNS CappedNetwork di-remap ke kontrak lama
    /// bays.voice code 4 (OpenAI TTS: bays.voice.tts agar pesan
    /// statusText tetap tampil). Error lain diteruskan utuh.
    private static func voiceNetworkData59(
        req: URLRequest, maxBytes: Int,
        errorDomain: String = "bays.voice") async throws -> (Data, URLResponse) {
        do {
            return try await CappedNetwork.data(
                for: req, maxBytes: maxBytes, maxRedirectHops: 2,
                hostPolicy: .bucketMatch) // RONDE33_C14_VOICE_REDIRECT_AND_BUCKET
        } catch let error as NSError where error.domain == "bays.dns" {
            throw NSError(domain: errorDomain, code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "DNS_BUCKET_MISMATCH: endpoint voice ditolak (RONDE33_C14)."])
        }
    }

    private static func transcribeWithGroqWhisper(wavData: Data, endpoint: VoiceEndpoint,
                                                  privacyLevel: PrivacyLevel,
                                                  language: String) async throws -> String {
        // Relatif baseURL profil: api.groq.com/openai/v1 -> .../audio/transcriptions;
        // proxy LiteLLM/internal dengan path /v1 juga benar.
        let url = try await validatedVoiceURL(endpoint: endpoint, path: "/audio/transcriptions",
                                        privacyLevel: privacyLevel,
                                        plaintextCode: "SECRET_STT_PLAINTEXT_BLOCKED",
                                        skipDNS: true) // RONDE59_VOICE_SKIP_DNS
        let apiKey = endpoint.apiKey
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let langShort = String(language.prefix(2)).lowercased()
        var body = Data()
        func addField(_ name: String, _ val: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(val)\r\n".utf8))
        }
        addField("model", "whisper-large-v3-turbo")
        addField("language", langShort.isEmpty ? "id" : langShort)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body

        let (data, resp) = try await voiceNetworkData59(req: req, maxBytes: CappedNetwork.voiceJSONMaxBytes) // RONDE59_VOICE_SKIP_DNS
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let text = obj["text"] as? String else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func transcribeWithGemini(wavData: Data, endpoint: VoiceEndpoint,
                                             privacyLevel: PrivacyLevel,
                                             language: String) async throws -> String {
        let url = try await validatedVoiceURL(
            endpoint: endpoint,
            path: "/models/gemini-2.5-flash:generateContent",
            privacyLevel: privacyLevel,
            plaintextCode: "SECRET_STT_PLAINTEXT_BLOCKED",
            skipDNS: true) // RONDE59_VOICE_SKIP_DNS
        let apiKey = endpoint.apiKey
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let payload: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["text": "Transkripsikan rekaman suara ini apa adanya tanpa tambahan komentar (bahasa utama: \(language)):"],
                    ["inlineData": ["mimeType": "audio/wav", "data": wavData.base64EncodedString()]],
                ],
            ]],
            "generationConfig": ["temperature": 0.0],
        ]
        req.httpBody = try SafeJSON103.data(withJSONObject: payload)
        let (data, resp) = try await voiceNetworkData59(req: req, maxBytes: CappedNetwork.voiceJSONMaxBytes) // RONDE59_VOICE_SKIP_DNS
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func synthesizeWithGeminiTTS(text: String, endpoint: VoiceEndpoint,
                                                privacyLevel: PrivacyLevel,
                                                voiceName: String) async throws -> Data? {
        let model = "gemini-2.5-flash-preview-tts"
        let url = try await validatedVoiceURL(
            endpoint: endpoint,
            path: "/models/\(model):generateContent",
            privacyLevel: privacyLevel,
            plaintextCode: "SECRET_TTS_PLAINTEXT_BLOCKED",
            skipDNS: true) // RONDE59_VOICE_SKIP_DNS
        let apiKey = endpoint.apiKey
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let cleanVoice = voiceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Kore" : voiceName
        let payload: [String: Any] = [
            "contents": [["parts": [["text": text]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": ["voiceName": cleanVoice],
                    ],
                ],
            ],
        ]
        req.httpBody = try SafeJSON103.data(withJSONObject: payload)
        let (data, resp) = try await voiceNetworkData59(req: req, maxBytes: CappedNetwork.voiceAudioMaxBytes) // RONDE59_VOICE_SKIP_DNS
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.first?["inlineData"] as? [String: Any],
              let b64 = inline["data"] as? String,
              let rawAudio = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.audioMaxBytes)
        else { return nil }

        let mime = (inline["mimeType"] as? String ?? "").lowercased()
        if mime.contains("wav") || rawAudio.starts(with: Data("RIFF".utf8)) {
            return rawAudio
        }
        // Gemini TTS mengembalikan raw PCM L16 24kHz mono -> bungkus header RIFF WAV 24000 Hz
        return PCM16MonoCollector.wrapPCM16AsWAV(pcmBytes: rawAudio, sampleRate: 24000)
    }

    private static func synthesizeWithOpenAITTS(text: String, endpoint: VoiceEndpoint,
                                                privacyLevel: PrivacyLevel,
                                                voiceName: String) async throws -> Data? {
        // Ronde 28 (C3) + 29 (C5): validasi endpoint yang sama
        // dengan LLMClient sebelum Bearer + teks balasan dikirim;
        // Secret menolak http non-loopback (SECRET_TTS_PLAINTEXT_BLOCKED).
        let url: URL
        do {
            url = try await validatedVoiceURL(endpoint: endpoint, path: "/audio/speech",
                                        privacyLevel: privacyLevel,
                                        plaintextCode: "SECRET_TTS_PLAINTEXT_BLOCKED",
                                        skipDNS: true) // RONDE59_VOICE_SKIP_DNS
        } catch let error as NSError {
            throw NSError(domain: "bays.voice.tts", code: error.code,
                          userInfo: [NSLocalizedDescriptionKey: error.localizedDescription])
        }
        let apiKey = endpoint.apiKey
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let openAIVoices: Set<String> = ["alloy", "echo", "fable", "onyx", "nova", "shimmer", "ash", "coral", "sage"]
        let chosenVoice = openAIVoices.contains(voiceName.lowercased()) ? voiceName.lowercased() : "nova"
        req.httpBody = try SafeJSON103.data(withJSONObject: [
            "model": "tts-1",
            "input": text,
            "voice": chosenVoice,
            "response_format": "mp3",
        ])
        let (data, resp) = try await voiceNetworkData59(req: req, maxBytes: CappedNetwork.voiceAudioMaxBytes, errorDomain: "bays.voice.tts") // RONDE59_VOICE_SKIP_DNS
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0), !data.isEmpty else { return nil }
        return data
    }
}

extension VoiceCallEngine: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.speechPulseTarget = Double.random(in: 0.52...0.92)
        }
    }

    // Ronde 9: delegate hanya menyelesaikan gate tepat-sekali milik
    // utterance/player yang masih aktif; resume listening diputuskan
    // speakReplyAndResumeListening sesudah cek generasi. Callback lama
    // tidak bisa memotong TTS baru atau men-nil-kan player baru.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.currentUtterance = nil
            self.playbackGate?.resolve()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.currentUtterance = nil
            self.playbackGate?.resolve()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
            self.playbackGate?.resolve()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
            self.playbackGate?.resolve()
        }
    }
}

// MARK: - Kolektor PCM 16kHz Mono Thread-Safe + Pembungkus WAV RIFF 44-Byte

final class PCM16MonoCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Int16] = []
    // Ronde 30 (B7): cap 60 detik selaras rotasi segmen ASR agar
    // ucapan panjang tidak terpotong di 25 detik.
    private let maxSamples = 16000 * 60
    /// Ronde 30 (B7): true bila audio terpotong cap; hasil cloud STT
    /// tidak boleh menimpa transkrip on-device yang lebih panjang.
    /// Akses ber-lock (ditulis thread audio, dibaca MainActor).
    private var cloudTruncatedFlag = false
    var cloudTruncated: Bool {
        lock.lock(); defer { lock.unlock() }
        return cloudTruncatedFlag
    }

    var sampleCount: Int {
        lock.lock(); defer { lock.unlock() }
        return samples.count
    }

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        cloudTruncatedFlag = false
        lock.unlock()
    }

    func appendFloatBuffer(_ buffer: AVAudioPCMBuffer, inputSampleRate: Double) {
        let len = Int(buffer.frameLength)
        guard len > 0, inputSampleRate > 0,
              let ch = buffer.floatChannelData?[0] else { return }
        // RONDE43_PCM_UPSAMPLE: input 8 kHz (HFP Bluetooth) wajib
        // di-upsample ke 16 kHz (cursor 0,5 = duplikasi nearest),
        // bukan ditulis apa adanya ke WAV berlabel 16 kHz.
        // RONDE46_VOICE_TAP_FORMAT_GUARD: rasio ter-clamp agar
        // sampleRate ekstrem tidak meledakkan loop/reserve thread audio.
        let ratio = min(max(inputSampleRate / 16000.0, 0.25), 4.0)
        var cursor: Double = 0
        var chunk: [Int16] = []
        chunk.reserveCapacity(Int(Double(len) / ratio) + 2)
        while Int(cursor) < len {
            let v = max(-1.0, min(1.0, ch[Int(cursor)]))
            chunk.append(Int16(v * 32767.0))
            cursor += ratio
        }
        lock.lock()
        if samples.count < maxSamples {
            let room = maxSamples - samples.count
            if chunk.count > room { cloudTruncatedFlag = true }
            samples.append(contentsOf: chunk.prefix(room))
        } else if !chunk.isEmpty {
            cloudTruncatedFlag = true
        }
        lock.unlock()
    }

    func buildWAVData() -> Data {
        lock.lock()
        let copy = samples
        lock.unlock()
        guard copy.count > 1600 else { return Data() }
        var pcmBytes = Data(capacity: copy.count * 2)
        for s in copy {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { pcmBytes.append(contentsOf: $0) }
        }
        return Self.wrapPCM16AsWAV(pcmBytes: pcmBytes, sampleRate: 16000)
    }

    static func wrapPCM16AsWAV(pcmBytes: Data, sampleRate: UInt32) -> Data {
        var out = Data(capacity: 44 + pcmBytes.count)
        let dataSize = UInt32(pcmBytes.count)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let audioFormat: UInt16 = 1
        let numChannels: UInt16 = 1
        let subchunk1Size: UInt32 = 16

        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        out.append(Data("RIFF".utf8))
        appendU32(chunkSize)
        out.append(Data("WAVE".utf8))
        out.append(Data("fmt ".utf8))
        appendU32(subchunk1Size)
        appendU16(audioFormat)
        appendU16(numChannels)
        appendU32(sampleRate)
        appendU32(byteRate)
        appendU16(blockAlign)
        appendU16(bitsPerSample)
        out.append(Data("data".utf8))
        appendU32(dataSize)
        out.append(pcmBytes)
        return out
    }
}
