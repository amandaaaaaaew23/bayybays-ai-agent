import Foundation
import Observation
import AVFoundation
import Speech

/// RONDE35_C5: resume tepat sekali untuk race timeout izin.
private final class OnceBoolBox: @unchecked Sendable {
    private let lock = NSLock(); private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }; claimed = true; return true
    }
}

@Observable
@MainActor
final class SpeechService: NSObject {
    var isRecording = false
    /// RONDE46_DICTATION_PENDING_CANCEL: start menunggu izin bisa
    /// dibatalkan (tap mic kedua / stop) sebelum mic menyala.
    private(set) var isStartingDictation = false
    private var startingDictationGeneration = 0
    var transcript = ""
    var isUsingOnDeviceRecognition = true
    /// Ronde 27: status dikte terlihat (on-device vs cloud Apple vs ditolak
    /// Secret) agar fallback cloud tidak pernah diam-diam.
    var dictationStatusText: String = ""
    /// Level privasi dikte terkunci saat startDictation (rotasi segmen
    /// memakai level yang sama, tidak bisa turun di tengah dikte).
    private(set) var dictationPrivacyLevel: PrivacyLevel = .publicMode
    var isSpeaking = false
    var speakingMessageID: UUID?

    private let synthesizer = AVSpeechSynthesizer()
    private let fallbackRecognizer = SFSpeechRecognizer()
    private var activeRecognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var rotationTask: Task<Void, Never>?
    private var accumulatedPrefix: String = ""
    private var currentSegmentText: String = ""
    private var isRotatingSegment = false
    private var activeLanguage: String = "id-ID"
    // Ronde 9: generasi anti double-start + identitas utterance delegate.
    private var dictationGeneration = 0
    private var currentUtterance: AVSpeechUtterance?
    /// RONDE128_SPEECH_RESTORE_GATE: sejajar ronde127 voice call.
    /// Dikte terikat bahasa+privasi pra-restore dan transkripnya
    /// masuk composer/draft chat ber-ID sama sesudah swap; TTS
    /// membacakan pesan/persona pra-restore. Fence Drive + jurnal
    /// bundle sama-sama memblokir. nonisolated agar tap audio
    /// realtime bisa menolak buffer sebelum ke Apple cloud STT.
    nonisolated static var restoreBlocked128: Bool {
        PersistenceStore.isRestoreFenced
            || PersistenceStore.bundleJournalPending
    }

    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    // RONDE35_C1_TTS_WATCHDOG
    private var ttsWatchdogTask: Task<Void, Never>?
    private var rotationsWithoutSpeech = 0

    override init() {
        super.init()
        synthesizer.delegate = self
        setupAudioSessionObservers()
    }

    private func setupAudioSessionObservers() {
        let nc = NotificationCenter.default
        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self else { return }
                if typeVal == AVAudioSession.InterruptionType.began.rawValue {
                    if self.isRecording { self.stopDictation() }
                    if self.isSpeaking { self.stopSpeaking() }
                }
            }
        }

        // RONDE35_C1_TTS_WATCHDOG: media services reset = stop bersih,
        // isSpeaking tidak boleh stuck selamanya.
        mediaResetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isRecording { self.stopDictation() }
                if self.isSpeaking { self.stopSpeaking() }
            }
        }
        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonVal = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                if reasonVal == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                   reasonVal == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue {
                    // Format hardware inputNode berubah saat sambung/lepas AirPods: rotasi bersih agar bebas NSException
                    self.rotateRecognitionSegment(recreateEngine: true)
                }
            }
        }
    }

    /// RONDE61_TTS_CHUNKS: pecah teks TTS jadi antrean utterance
    /// <=maxChars di batas kalimat/spasi; gabungan chunk = teks utuh.
    nonisolated static func ttsChunks61(_ text: String, maxChars: Int = 1_000) -> [String] {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var chunks: [String] = []
        while rest.count > maxChars {
            let head = Array(rest.prefix(maxChars))
            var cut = maxChars
            if let i = head.lastIndex(where: { ".!?\u{2026}\n".contains($0) }), i > maxChars / 2 {
                cut = i + 1
            } else if let i = head.lastIndex(where: { $0 == " " }), i > maxChars / 2 {
                cut = i
            }
            let piece = String(rest.prefix(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { chunks.append(piece) }
            rest = String(rest.dropFirst(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !rest.isEmpty { chunks.append(rest) }
        return chunks
    }

    /// RONDE61_TTS_WATCHDOG_RATE: watchdog diskalakan rate; bila
    /// synthesizer masih bicara saat watchdog jatuh, pasang ulang
    /// (bukan memotong ucapan sah), berhenti hanya bila macet diam.
    private func armTTSWatchdog61(utterance: AVSpeechUtterance, seconds: Double) {
        ttsWatchdogTask?.cancel()
        ttsWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 1) * 1_000_000_000))
            guard let self, !Task.isCancelled,
                  self.currentUtterance === utterance else { return }
            // RONDE128_SPEECH_RESTORE_GATE
            if Self.restoreBlocked128 { self.stopSpeaking(); return }
            if self.synthesizer.isSpeaking {
                self.armTTSWatchdog61(utterance: utterance, seconds: 30)
            } else {
                self.stopSpeaking()
            }
        }
    }

    func speak(_ text: String, language: String, rate: Double, messageID: UUID? = nil) {
        // RONDE128_SPEECH_RESTORE_GATE: TTS tidak mulai selama
        // restore; percobaan speak juga membungkam ucapan
        // pra-restore yang masih jalan (purge callback AppStore).
        guard !Self.restoreBlocked128 else { stopSpeaking(); return }
        // Ronde 9 (V5): TTS chat ditolak, bukan antre, selama panggilan
        // suara memegang sesi audio.
        // RONDE64_TTS_CLAIM_RELEASE: claim gagal karena apply kategori
        // gagal meninggalkan owner speechTTS di arbiter; lepas bila
        // memang tidak sedang bicara (no-op bila ditolak voiceCall).
        guard AudioSessionArbiter.shared.claim(.speechTTS) else {
            if !isSpeaking { AudioSessionArbiter.shared.release(.speechTTS) }
            return
        }
        if isRecording {
            stopDictation()
        }
        stopSpeaking()
        // stopSpeaking melepas claim di atas; ambil lagi untuk utterance ini.
        guard AudioSessionArbiter.shared.claim(.speechTTS) else {
            if !isSpeaking { AudioSessionArbiter.shared.release(.speechTTS) }
            return
        }
        // RONDE61_SPEAK_CAP: cap 20.000 char SEBELUM regex agar
        // balasan raksasa tidak membekukan MainActor; truncasi
        // diucapkan terang, bukan diam-diam.
        let capped61 = String(text.prefix(20_000))
        var clean = capped61
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " blok kode ", options: .regularExpression)
            .replacingOccurrences(of: "[#*_>`]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 20_000, !clean.isEmpty {
            clean += " Teks dipotong pada batas dua puluh ribu karakter."
        }
        guard !clean.isEmpty else {
            AudioSessionArbiter.shared.release(.speechTTS)
            return
        }
        // RONDE61_TTS_CHUNKS: antrean utterance <=1.000 char;
        // currentUtterance = chunk terakhir (delegate selesai).
        let chunks61 = Self.ttsChunks61(clean)
        var lastUtterance: AVSpeechUtterance?
        for chunk in chunks61 {
            let utterance = AVSpeechUtterance(string: chunk)
            utterance.voice = AVSpeechSynthesisVoice(language: language)
            utterance.rate = Float(rate)
            synthesizer.speak(utterance)
            lastUtterance = utterance
        }
        guard let utterance = lastUtterance else {
            AudioSessionArbiter.shared.release(.speechTTS)
            return
        }
        speakingMessageID = messageID
        isSpeaking = true
        currentUtterance = utterance
        // RONDE61_TTS_WATCHDOG_RATE: ~12 char/dtk pada rate 1,0.
        let clampedRate61 = min(max(rate, 0.05), 1.0)
        armTTSWatchdog61(utterance: utterance,
                         seconds: min(max(Double(clean.count) / (12.0 * clampedRate61) + 15, 20), 1_800))
    }

    func stopSpeaking() {
        ttsWatchdogTask?.cancel(); ttsWatchdogTask = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        currentUtterance = nil
        isSpeaking = false
        speakingMessageID = nil
        AudioSessionArbiter.shared.release(.speechTTS)
    }

    /// Ronde 27: pemanggil wajib meneruskan level privasi chat aktif;
    /// default .publicMode hanya untuk pemanggil lama di file lain yang
    /// belum meneruskan (lihat laporan ronde 27 klaster D).
    func startDictation(language: String, privacyLevel: PrivacyLevel = .publicMode) async -> Bool {
        // RONDE128_SPEECH_RESTORE_GATE: dikte tidak mulai selama
        // restore fence/jurnal bundle (privasi+bahasa pra-restore,
        // transkrip menyeberang ke composer hasil restore).
        guard !Self.restoreBlocked128 else {
            purgeForRestore128()
            dictationStatusText = "RESTORE_IN_PROGRESS_RONDE128: restore sedang berjalan; dikte tidak dimulai, coba lagi sesudah restore selesai."
            return false
        }
        // Ronde 9 (V5): dikte ditolak selama panggilan suara aktif.
        guard !AudioSessionArbiter.shared.isHeld(by: .voiceCall) else { return false }
        if isSpeaking { stopSpeaking() }
        if isRecording || audioEngine != nil { stopDictation() }
        dictationGeneration += 1
        let generation = dictationGeneration
        // RONDE46_DICTATION_PENDING_CANCEL
        startingDictationGeneration = generation
        isStartingDictation = true
        // RONDE61_DICTATION_STATUS: status sukses lama tidak boleh
        // tampil sebagai error start berikutnya.
        dictationStatusText = "" 
        defer {
            if startingDictationGeneration == generation {
                isStartingDictation = false
            }
        }

        // RONDE35_C5_PERMISSION_TIMEOUT: callback izin hilang tidak
        // boleh menggantung startDictation selamanya (15 dtk).
        let speechAuth = await Self.withTimeout15 {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
            }
        }
        guard speechAuth, generation == dictationGeneration else {
            if generation == dictationGeneration {
                dictationStatusText = "Izin pengenalan suara belum aktif; dikte tidak dimulai."
            }
            return false
        }
        // RONDE61_DICTATION_MIC_TIMEOUT: izin mic ber-timeout 15 dtk
        // sama seperti izin speech (callback hilang != menggantung).
        let micAuth = await Self.withTimeout15 {
            await AVAudioApplication.requestRecordPermission()
        }
        if !micAuth, generation == dictationGeneration {
            dictationStatusText = "Izin mikrofon belum aktif; dikte tidak dimulai."
        }
        // Panggilan kedua yang menang selama await izin: yang ini batal,
        // tidak menimpa task/engine pemenang (V3 double-start).
        guard micAuth, generation == dictationGeneration, !isRecording else { return false }
        // RONDE128_SPEECH_RESTORE_GATE: fence bisa mulai selama
        // dialog izin tampil; cek ulang sebelum mic/capture.
        guard !Self.restoreBlocked128 else {
            dictationStatusText = "RESTORE_IN_PROGRESS_RONDE128: restore mulai selama izin; dikte dibatalkan."
            return false
        }

        let cleanLang = language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "id-ID" : language
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: cleanLang)) ?? self.fallbackRecognizer
        guard let recognizer, recognizer.isAvailable else {
            // RONDE61_DICTATION_STATUS
            dictationStatusText = "Pengenalan suara bahasa \(cleanLang) tidak tersedia; dikte tidak dimulai."
            if privacyLevel == .secret {
                dictationStatusText = "SECRET_VOICE_STT_UNAVAILABLE: pengenalan suara bahasa \(cleanLang) tidak tersedia; dikte Secret tidak dimulai."
            }
            return false
        }
        // Ronde 27 gerbang Secret dikte (fail-closed): hanya Apple on-device;
        // bila tidak didukung, tolak — jangan fallback cloud Apple diam-diam.
        if privacyLevel == .secret, !recognizer.supportsOnDeviceRecognition {
            dictationStatusText = "SECRET_VOICE_STT_UNAVAILABLE: dikte Secret butuh pengenalan suara on-device bahasa \(cleanLang); dikte tidak dimulai."
            isUsingOnDeviceRecognition = false
            return false
        }

        // Kunci level hanya untuk sesi yang benar-benar mulai (pemenang
        // double-start), agar panggilan kalah tidak menurunkan level sesi aktif.
        dictationPrivacyLevel = privacyLevel
        activeLanguage = cleanLang
        activeRecognizer = recognizer
        accumulatedPrefix = ""
        currentSegmentText = ""
        transcript = ""
        isRotatingSegment = false
        // RONDE43_DICTATION_COUNTER: counter rotasi senyap tidak
        // terbawa antar sesi dikte.
        rotationsWithoutSpeech = 0

        guard startCaptureSegment(with: recognizer, recreateEngine: true) else {
            stopDictation()
            return false
        }
        isRecording = true
        schedule50SecondRotation()
        return true
    }

    private func startCaptureSegment(with recognizer: SFSpeechRecognizer, recreateEngine: Bool) -> Bool {
        // RONDE128_SPEECH_RESTORE_GATE: rotasi segmen/route-change
        // tidak menyalakan capture baru selama restore.
        guard !Self.restoreBlocked128 else {
            dictationStatusText = "RESTORE_IN_PROGRESS_RONDE128: restore sedang berjalan; dikte dihentikan."
            return false
        }
        do {
            guard AudioSessionArbiter.shared.claim(.dictation) else { return false }
            // Task/request segmen lama dibatalkan sebelum ditimpa (V3).
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil

            let engine: AVAudioEngine
            if recreateEngine {
                audioEngine?.stop()
                audioEngine?.inputNode.removeTap(onBus: 0)
                engine = AVAudioEngine()
            } else if let existing = audioEngine {
                engine = existing
                engine.inputNode.removeTap(onBus: 0)
            } else {
                engine = AVAudioEngine()
            }

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            // Privasi ASR (#23): wajibkan pengenalan on-device bila didukung perangkat.
            // Ronde 27: Secret fail-closed di setiap segmen (termasuk rotasi) —
            // tanpa dukungan on-device segmen ditolak, bukan cloud Apple.
            if dictationPrivacyLevel == .secret {
                guard recognizer.supportsOnDeviceRecognition else {
                    dictationStatusText = "SECRET_VOICE_STT_UNAVAILABLE: dikte Secret dihentikan, on-device tidak tersedia."
                    return false
                }
                req.requiresOnDeviceRecognition = true
                isUsingOnDeviceRecognition = true
                dictationStatusText = "Dikte Secret (on-device)"
            } else if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
                isUsingOnDeviceRecognition = true
                dictationStatusText = "Dikte on-device"
            } else {
                // Publik/personal: perilaku existing, tetapi fallback cloud
                // Apple kini berstatus terlihat, tidak diam-diam.
                req.requiresOnDeviceRecognition = false
                isUsingOnDeviceRecognition = false
                dictationStatusText = "Dikte cloud Apple (bahasa belum tersedia on-device)"
            }

            let input = engine.inputNode
            Self.installAudioTap(on: input, request: req)
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }

            self.audioEngine = engine
            self.request = req
            let reqRef = req
            self.task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.request === reqRef else { return }
                    // RONDE128_SPEECH_RESTORE_GATE: hasil yang tiba
                    // sesudah fence mulai tidak masuk transcript/
                    // composer; sesi dibersihkan utuh.
                    if Self.restoreBlocked128 {
                        self.purgeForRestore128()
                        return
                    }
                    if let result {
                        let seg = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.currentSegmentText = seg
                        if self.accumulatedPrefix.isEmpty {
                            self.transcript = seg
                        } else if seg.isEmpty {
                            self.transcript = self.accumulatedPrefix
                        } else {
                            self.transcript = self.accumulatedPrefix + " " + seg
                        }
                    }
                    if (error != nil || (result?.isFinal ?? false)) && !self.isRotatingSegment {
                        self.stopDictation()
                    }
                }
            }
            return true
        } catch {
            return false
        }
    }

    /// Rotasi otomatis di detik ke-50 agar tidak terputus batas keras 60 detik Apple SFSpeechRecognizer.
    private func schedule50SecondRotation() {
        rotationTask?.cancel()
        rotationTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard !Task.isCancelled, self.isRecording else { break }
                // RONDE128_SPEECH_RESTORE_GATE
                if Self.restoreBlocked128 {
                    self.purgeForRestore128(); break
                }
                self.rotateRecognitionSegment(recreateEngine: false)
            }
        }
    }

    private func rotateRecognitionSegment(recreateEngine: Bool) {
        guard isRecording else { return }
        guard let recognizer = activeRecognizer, recognizer.isAvailable else {
            // RONDE35_C3_NO_SPEECH_CAP: recognizer mati = stop jujur,
            // bukan isRecording zombie.
            dictationStatusText = "Pengenalan suara tidak tersedia; dikte dihentikan."
            stopDictation(); return
        }
        // RONDE35_C3_NO_SPEECH_CAP: 6 rotasi (~5 mnt) tanpa ucapan =
        // stop, mic tidak menyala selamanya.
        if currentSegmentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rotationsWithoutSpeech += 1
            if rotationsWithoutSpeech >= 6 {
                dictationStatusText = "Tidak terdengar ucapan; dikte dihentikan. Ketuk mic untuk coba lagi."
                stopDictation(); return
            }
        } else { rotationsWithoutSpeech = 0 }
        // RONDE46_DICTATION_TRANSCRIPT_CAP: prefix tanpa batas =
        // mic/transkrip tumbuh selamanya + salinan O(n^2) per partial.
        if accumulatedPrefix.count + currentSegmentText.count > 20_000 {
            dictationStatusText = "Batas transkrip dikte tercapai; dikte dihentikan."
            stopDictation(); return
        }
        isRotatingSegment = true
        let latest = currentSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !latest.isEmpty {
            accumulatedPrefix = accumulatedPrefix.isEmpty ? latest : (accumulatedPrefix + " " + latest)
            currentSegmentText = ""
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil

        let ok = startCaptureSegment(with: recognizer, recreateEngine: recreateEngine)
        isRotatingSegment = false
        if !ok {
            stopDictation()
        }
    }

    /// Helper nonisolated agar closure tap berjalan aman di realtime audio thread tanpa assert MainActor.
    nonisolated private static func installAudioTap(
        on input: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.removeTap(onBus: 0)
        let hwFormat = input.outputFormat(forBus: 0)
        let validFormat: AVAudioFormat? = (hwFormat.sampleRate > 0 && hwFormat.channelCount > 0) ? hwFormat : nil
        input.installTap(onBus: 0, bufferSize: 1024, format: validFormat) { buffer, _ in
            // RONDE128_SPEECH_RESTORE_GATE: buffer selama restore
            // tidak diteruskan ke recognizer (termasuk cloud Apple
            // untuk level non-Secret) walau sesi mulai sebelumnya.
            guard !SpeechService.restoreBlocked128 else { return }
            request.append(buffer)
        }
    }

    /// RONDE35_C5_PERMISSION_TIMEOUT helper: race operasi vs 15 dtk,
    /// resume tepat sekali.
    private static func withTimeout15(
        _ op: @escaping @Sendable () async -> Bool) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let box = OnceBoolBox()
            Task { let v = await op(); if box.claim() { cont.resume(returning: v) } }
            Task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if box.claim() { cont.resume(returning: false) }
            }
        }
    }

    /// RONDE128_SPEECH_RESTORE_GATE: purge restore (Drive +
    /// bundle, via callback AppStore) mengakhiri dikte+TTS dan
    /// membersihkan transkrip semua level, bukan hanya Secret;
    /// stopDictation menaikkan generasi sehingga start yang
    /// menunggu izin ikut batal.
    func purgeForRestore128() {
        stopDictation()
        transcript = ""
        accumulatedPrefix = ""
        currentSegmentText = ""
        stopSpeaking()
        dictationStatusText = "RESTORE_IN_PROGRESS_RONDE128: restore sedang berjalan; dikte dan suara dihentikan."
    }

    func stopDictation() {
        // RONDE46_DICTATION_PENDING_CANCEL: stop membatalkan start
        // yang masih menunggu izin, bukan hanya sesi aktif.
        dictationGeneration += 1
        isStartingDictation = false
        rotationTask?.cancel()
        rotationTask = nil
        isRotatingSegment = false
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        audioEngine = nil
        request = nil
        task = nil
        isRecording = false
        // Ronde 27: sisa transkrip Secret dibersihkan saat berhenti
        // (teks yang sudah masuk composer tidak disentuh).
        if dictationPrivacyLevel == .secret {
            transcript = ""
            accumulatedPrefix = ""
            currentSegmentText = ""
        }
        AudioSessionArbiter.shared.release(.dictation)
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    // Identitas utterance: didFinish/didCancel lama tidak mengosongkan
    // status utterance baru.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            // RONDE128_SPEECH_RESTORE_GATE
            if Self.restoreBlocked128 { self.stopSpeaking(); return }
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }
    // RONDE35_C1_TTS_WATCHDOG: pause sistem tanpa continue = stop
    // sesudah 10 dtk agar isSpeaking tidak stuck.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.ttsWatchdogTask?.cancel()
            self.ttsWatchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !Task.isCancelled,
                      self.currentUtterance === utterance else { return }
                self.stopSpeaking()
            }
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }
    // RONDE61_TTS_DIDCONTINUE: pause sistem yang lanjut lagi
    // memasang ulang watchdog penuh; watchdog pause 10 dtk tidak
    // membunuh ucapan yang sudah jalan lagi.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.armTTSWatchdog61(utterance: utterance, seconds: 120)
        }
    }
}
