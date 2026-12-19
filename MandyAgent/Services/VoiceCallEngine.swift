import Foundation
import Observation
import AVFoundation
import Speech
import UIKit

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

    func startCall(settings: AppSettings, chatID: UUID? = nil,
                   privacyLevel: PrivacyLevel) async {
        // Ronde 9: tap ganda / start saat dialog izin tampil = 1 sesi saja.
        guard !isCallActive, !isStartingCall else { return }
        isStartingCall = true
        defer { isStartingCall = false }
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

        let micOK = await AVAudioApplication.requestRecordPermission()
        guard micOK else {
            statusText = "Izin mikrofon ditolak. Aktifkan di Pengaturan iOS."
            return
        }
        let speechOK = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
        guard speechOK else {
            statusText = "Izin pengenalan suara ditolak. Aktifkan di Pengaturan iOS."
            return
        }
        // Sheet ditutup/Akhiri saat dialog izin tampil: jangan nyalakan mic
        // tanpa UI (endCall menaikkan callGeneration).
        guard generation == callGeneration, !isCallActive else { return }

        callGeneration += 1
        isCallActive = true
        AudioSessionArbiter.shared.claim(.voiceCall)
        startLipSyncTicker()
        await beginListeningTurn()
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
        interruptedPhase = nil
        guard isCallActive else {
            // Tetap hentikan sisa playback/capture yatim, tanpa release
            // arbiter yang tidak kita pegang.
            stopAudioCapture()
            stopAllPlayback()
            clearSessionRemnants()
            return
        }
        isCallActive = false
        silenceTimerTask?.cancel()
        activeTurnTask?.cancel()
        activeTurnTask = nil
        lipSyncTimerTask?.cancel()
        stopAudioCapture()
        stopAllPlayback()
        expression = .idle
        audioLevel = 0
        statusText = "Panggilan selesai"
        clearSessionRemnants()
        // Engine/player sudah berhenti di atas: aman release (anti-isBusy).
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

    /// Barge-in: memutus bicara AI / proses saat ini dan langsung mendengarkan user.
    func bargeIn(settings: AppSettings? = nil) {
        if let settings {
            latestSettings = settings
            currentConfig = settings.voiceCallConfig
        }
        callGeneration += 1
        activeTurnTask?.cancel()
        activeTurnTask = nil
        stopAllPlayback()
        assistantLiveText = ""
        guard isCallActive else { return }
        Task { await beginListeningTurn() }
    }

    /// User menekan tombol Kirim Ucapan sekarang tanpa menunggu timer hening.
    func commitUserUtteranceNow() {
        guard expression == .listening, !isCommittingUtterance else { return }
        Task { await finishListeningAndRespond() }
    }

    // MARK: - Mendengarkan (STT On-Device + Buffer Cloud)

    private func beginListeningTurn(preserveExistingTranscript: Bool = false) async {
        guard isCallActive else { return }
        stopAllPlayback()
        stopAudioCapture()
        isCommittingUtterance = false
        isRotatingASRSegment = false
        if !preserveExistingTranscript {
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
            AudioSessionArbiter.shared.claim(.voiceCall)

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

            // Rotasi task ASR otomatis di detik ke-50 agar ucapan > 1 menit tidak diputus limit Apple
            asrRotationTask?.cancel()
            asrRotationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard let self, !Task.isCancelled, self.isCallActive,
                      generation == self.asrGeneration,
                      self.expression == .listening, !self.isCommittingUtterance else { return }
                self.isRotatingASRSegment = true
                if !self.currentSegmentTranscript.isEmpty {
                    self.segmentTranscriptPrefix = self.segmentTranscriptPrefix.isEmpty
                        ? self.currentSegmentTranscript
                        : (self.segmentTranscriptPrefix + " " + self.currentSegmentTranscript)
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
                                self.liveTranscript = combined
                                self.scheduleAutoEndpointSilence()
                            }
                            if self.isRotatingASRSegment { return }
                            if result.isFinal && !self.isCommittingUtterance && !combined.isEmpty {
                                await self.finishListeningAndRespond()
                            }
                        } else if !self.isRotatingASRSegment && error != nil && !self.liveTranscript.isEmpty && !self.isCommittingUtterance {
                            await self.finishListeningAndRespond()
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

    private func stopAudioCapture() {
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
        let recordedWAV = pcmCollector.buildWAVData()
        stopAudioCapture()

        expression = .thinking
        audioLevel = 0.08
        statusText = "Memproses suara…"

        activeTurnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var finalUserText = fallbackOnDeviceText
            var sttLabel = "iOS On-Device"

            if self.currentConfig.sttMode == "groqWhisper", !recordedWAV.isEmpty,
               let groqKey = Self.findGroqAPIKey(settings: self.latestSettings, privacyLevel: self.sessionPrivacyLevel) {
                self.statusText = "Transkripsi Groq Whisper…"
                if let cloudText = try? await Self.transcribeWithGroqWhisper(wavData: recordedWAV, apiKey: groqKey, language: self.currentConfig.language),
                   !cloudText.isEmpty {
                    finalUserText = cloudText
                    sttLabel = "Groq Whisper"
                }
            } else if self.currentConfig.sttMode == "geminiAudio", !recordedWAV.isEmpty,
                      let geminiKey = Self.findGeminiAPIKey(settings: self.latestSettings, privacyLevel: self.sessionPrivacyLevel) {
                self.statusText = "Transkripsi Gemini Audio…"
                if let cloudText = try? await Self.transcribeWithGemini(wavData: recordedWAV, apiKey: geminiKey, language: self.currentConfig.language),
                   !cloudText.isEmpty {
                    finalUserText = cloudText
                    sttLabel = "Gemini STT"
                }
            }

            if Task.isCancelled || !self.isCallActive { return }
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
            let reply: String
            if let askHandler = self.askModelStreamHandler, let originChatID {
                reply = await askHandler(finalUserText, originChatID, originPrivacy) { [weak self] partial in
                    guard let self, self.sessionEpoch == epoch,
                          self.callGeneration == generation,
                          self.isCallActive else { return }
                    self.assistantLiveText = partial
                }
            } else if originChatID == nil {
                reply = "VOICE_ORIGIN_CHAT_UNKNOWN: chat asal panggilan tidak diketahui; balasan tidak diminta agar tidak masuk chat yang salah."
            } else {
                reply = "Mesin model belum terhubung."
            }

            if Task.isCancelled || !self.isCallActive
                || self.sessionEpoch != epoch { return }
            let cleanReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            self.assistantLiveText = cleanReply
            self.turns.append(VoiceTurn(role: .assistant, text: cleanReply, modeUsed: self.currentConfig.ttsMode))

            if self.currentConfig.saveTranscriptToChat, let originChatID {
                self.appendTurnToChatHandler?(finalUserText, cleanReply,
                                              originChatID, originPrivacy)
                self.savedTurnPairCount += 1
            }

            await self.speakReplyAndResumeListening(cleanReply)
        }
    }

    // MARK: - Pembacaan Balasan (Cloud TTS atau AVSpeechSynthesizer) + Barge-In Mic Watch

    private func speakReplyAndResumeListening(_ text: String) async {
        guard isCallActive else { return }
        let generation = callGeneration
        func stillCurrent() -> Bool {
            generation == callGeneration && isCallActive && !Task.isCancelled
        }
        let spokenClean = text
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " blok kode ", options: .regularExpression)
            .replacingOccurrences(of: "[#*_>`~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spokenClean.isEmpty else {
            await beginListeningTurn()
            return
        }

        expression = .speaking
        statusText = "Berbicara… (ketuk avatar untuk memotong)"
        bargeInStreak = 0
        let gate = SingleShotPlaybackGate()
        playbackGate = gate

        // Pasang pemantau mic ringan untuk voice barge-in bila diaktifkan
        if currentConfig.bargeInEnabled {
            startBargeInMicMonitor(generation: generation)
        }

        // Cloud TTS bila dipilih & key tersedia. Ronde 9 (V1): batal/
        // Akhiri/barge-in/interupsi = berhenti total, BUKAN fallback
        // on-device; fallback hanya kegagalan jaringan/API generasi ini.
        var cloudData: Data?
        var cloudAttempted = false
        do {
            // Ronde 27: pencari key menyaring canHandleSecretChat saat Secret;
            // tanpa profil TTS lolos, cloudAttempted tetap false dan jalur
            // di bawah memaksa AVSpeechSynthesizer lokal.
            if currentConfig.ttsMode == "geminiTTS",
               let geminiKey = Self.findGeminiAPIKey(settings: latestSettings, privacyLevel: sessionPrivacyLevel) {
                cloudAttempted = true
                cloudData = try await Self.synthesizeWithGeminiTTS(
                    text: String(spokenClean.prefix(1500)),
                    apiKey: geminiKey,
                    voiceName: currentConfig.cloudTTSVoice)
            } else if currentConfig.ttsMode == "openAITTS",
                      let tts = Self.findOpenAICompatTTSKey(settings: latestSettings, privacyLevel: sessionPrivacyLevel) {
                cloudAttempted = true
                cloudData = try await Self.synthesizeWithOpenAITTS(
                    text: String(spokenClean.prefix(1500)),
                    baseURL: tts.baseURL,
                    apiKey: tts.apiKey,
                    allowInsecureLocalHTTP: tts.allowInsecureLocalHTTP,
                    privacyLevel: sessionPrivacyLevel,
                    voiceName: currentConfig.cloudTTSVoice)
            }
        } catch is CancellationError {
            return
        } catch {
            // Gagal/diblokir policy: fallback on-device di bawah.
            cloudData = nil
            let nsError = error as NSError
            if nsError.domain == "bays.voice.tts", stillCurrent() {
                statusText = "TTS cloud diblokir (\(nsError.localizedDescription)) — memakai suara on-device."
            }
        }
        guard stillCurrent() else { return }

        if cloudAttempted, let cloudData, playAudioData(cloudData) {
            await waitPlaybackGate(gate, spokenClean: spokenClean)
            guard stillCurrent(), expression == .speaking else { return }
            await beginListeningTurn()
            return
        }
        guard stillCurrent() else { return }

        // Default / Fallback: On-Device AVSpeechSynthesizer Bahasa Indonesia
        let utterance = AVSpeechUtterance(string: spokenClean)
        if !currentConfig.voiceIdentifier.isEmpty,
           let customVoice = AVSpeechSynthesisVoice(identifier: currentConfig.voiceIdentifier) {
            utterance.voice = customVoice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: currentConfig.language.isEmpty ? "id-ID" : currentConfig.language)
        }
        utterance.rate = Float(min(max(currentConfig.rate, 0.25), 0.75))
        utterance.pitchMultiplier = Float(min(max(currentConfig.pitch, 0.5), 1.8))

        AudioSessionArbiter.shared.claim(.voiceCall)
        speechPulseTarget = 0.55
        currentUtterance = utterance
        synthesizer.speak(utterance)
        await waitPlaybackGate(gate, spokenClean: spokenClean)
        guard stillCurrent(), expression == .speaking else { return }
        await beginListeningTurn()
    }

    /// Tunggu playback selesai tepat sekali: didFinish/didCancel/error
    /// decode/stop manual menyelesaikan gate; timeout pengaman mencegah
    /// await menggantung bila delegate tidak pernah datang.
    private func waitPlaybackGate(_ gate: SingleShotPlaybackGate, spokenClean: String) async {
        let timeoutSeconds = min(max(Double(spokenClean.count) / 8.0 + 15.0, 20.0), 180.0)
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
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
        do {
            AudioSessionArbiter.shared.claim(.voiceCall)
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
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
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
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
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
        case "groqWhisper": return findGroqAPIKey(settings: settings, privacyLevel: .secret) != nil
        case "geminiAudio": return findGeminiAPIKey(settings: settings, privacyLevel: .secret) != nil
        default: return false
        }
    }

    static func findGeminiAPIKey(settings: AppSettings, privacyLevel: PrivacyLevel = .publicMode) -> String? {
        for p in settings.profiles where (p.kind == .gemini || p.baseURL.lowercased().contains("googleapis.com"))
            && secretVoiceAllowed(p, privacyLevel: privacyLevel) {
            let k = KeychainStore.loadStatus(account: p.keychainAccount).value ?? ""
            if !k.isEmpty { return k }
        }
        return nil
    }

    static func findGroqAPIKey(settings: AppSettings, privacyLevel: PrivacyLevel = .publicMode) -> String? {
        for p in settings.profiles where p.baseURL.lowercased().contains("groq.com")
            && secretVoiceAllowed(p, privacyLevel: privacyLevel) {
            let k = KeychainStore.loadStatus(account: p.keychainAccount).value ?? ""
            if !k.isEmpty { return k }
        }
        return nil
    }

    /// Ronde 28 (C3): ikut membawa `allowInsecureLocalHTTP` profil asal
    /// key agar TTS OpenAI melewati ModelEndpointPolicy yang sama
    /// dengan LLMClient, bukan POST Bearer tanpa validasi endpoint.
    static func findOpenAICompatTTSKey(settings: AppSettings, privacyLevel: PrivacyLevel = .publicMode)
        -> (baseURL: String, apiKey: String, allowInsecureLocalHTTP: Bool)? {
        let active = settings.activeProfile
        if active.kind == .openAI, secretVoiceAllowed(active, privacyLevel: privacyLevel) {
            let k = KeychainStore.loadStatus(account: active.keychainAccount).value ?? ""
            if !k.isEmpty && !active.baseURL.lowercased().contains("groq.com") && !active.baseURL.lowercased().contains("openrouter.ai") {
                return (active.baseURL, k, active.allowInsecureLocalHTTP)
            }
        }
        for p in settings.profiles where p.kind == .openAI && p.baseURL.lowercased().contains("api.openai.com")
            && secretVoiceAllowed(p, privacyLevel: privacyLevel) {
            let k = KeychainStore.loadStatus(account: p.keychainAccount).value ?? ""
            if !k.isEmpty { return (p.baseURL, k, p.allowInsecureLocalHTTP) }
        }
        return nil
    }

    private static func transcribeWithGroqWhisper(wavData: Data, apiKey: String, language: String) async throws -> String {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return "" }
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

        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.voiceJSONMaxBytes)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let text = obj["text"] as? String else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func transcribeWithGemini(wavData: Data, apiKey: String, language: String) async throws -> String {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent") else { return "" }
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
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.voiceJSONMaxBytes)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func synthesizeWithGeminiTTS(text: String, apiKey: String, voiceName: String) async throws -> Data? {
        let model = "gemini-2.5-flash-preview-tts"
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else { return nil }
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
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.voiceAudioMaxBytes)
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

    private static func synthesizeWithOpenAITTS(text: String, baseURL: String, apiKey: String,
                                                allowInsecureLocalHTTP: Bool,
                                                privacyLevel: PrivacyLevel,
                                                voiceName: String) async throws -> Data? {
        // Ronde 28 (C3): validasi endpoint yang sama dengan LLMClient
        // sebelum Bearer + teks balasan dikirim. https api.openai.com
        // dan http loopback (127.0.0.1/localhost) tetap jalan; http
        // publik/reserved/userinfo ditolak; http LAN butuh opt-in profil.
        if let code = ModelEndpointPolicy.validateBaseURL(
            baseURL, apiKey: apiKey,
            allowInsecureLocalHTTP: allowInsecureLocalHTTP,
            freeCandidate: false) {
            throw NSError(domain: "bays.voice.tts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: code])
        }
        // Sesi Secret: semua http non-loopback ditolak walau opt-in LAN
        // profil aktif — teks balasan Secret tidak keluar plaintext.
        if privacyLevel == .secret,
           let comps = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
           comps.scheme?.lowercased() == "http",
           let host = comps.host,
           ModelEndpointPolicy.classifyHost(host) != .loopback {
            throw NSError(domain: "bays.voice.tts", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "SECRET_TTS_PLAINTEXT_BLOCKED"])
        }
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/audio/speech") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let openAIVoices: Set<String> = ["alloy", "echo", "fable", "onyx", "nova", "shimmer", "ash", "coral", "sage"]
        let chosenVoice = openAIVoices.contains(voiceName.lowercased()) ? voiceName.lowercased() : "nova"
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "tts-1",
            "input": text,
            "voice": chosenVoice,
            "response_format": "mp3",
        ])
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.voiceAudioMaxBytes)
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
    private let maxSamples = 16000 * 25 // maks 25 detik per giliran

    var sampleCount: Int {
        lock.lock(); defer { lock.unlock() }
        return samples.count
    }

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func appendFloatBuffer(_ buffer: AVAudioPCMBuffer, inputSampleRate: Double) {
        let len = Int(buffer.frameLength)
        guard len > 0, let ch = buffer.floatChannelData?[0] else { return }
        let ratio = max(inputSampleRate / 16000.0, 1.0)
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
            samples.append(contentsOf: chunk.prefix(room))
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
