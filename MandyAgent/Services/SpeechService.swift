import Foundation
import Observation
import AVFoundation
import Speech

@Observable
@MainActor
final class SpeechService: NSObject {
    var isRecording = false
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

    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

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

    func speak(_ text: String, language: String, rate: Double, messageID: UUID? = nil) {
        // Ronde 9 (V5): TTS chat ditolak, bukan antre, selama panggilan
        // suara memegang sesi audio.
        guard AudioSessionArbiter.shared.claim(.speechTTS) else { return }
        if isRecording {
            stopDictation()
        }
        stopSpeaking()
        // stopSpeaking melepas claim di atas; ambil lagi untuk utterance ini.
        guard AudioSessionArbiter.shared.claim(.speechTTS) else { return }
        let clean = text
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " blok kode ", options: .regularExpression)
            .replacingOccurrences(of: "[#*_>`]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            AudioSessionArbiter.shared.release(.speechTTS)
            return
        }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        utterance.rate = Float(rate)
        speakingMessageID = messageID
        isSpeaking = true
        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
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
        // Ronde 9 (V5): dikte ditolak selama panggilan suara aktif.
        guard !AudioSessionArbiter.shared.isHeld(by: .voiceCall) else { return false }
        if isSpeaking { stopSpeaking() }
        if isRecording || audioEngine != nil { stopDictation() }
        dictationGeneration += 1
        let generation = dictationGeneration

        let speechAuth = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
        guard speechAuth, generation == dictationGeneration else { return false }
        let micAuth = await AVAudioApplication.requestRecordPermission()
        // Panggilan kedua yang menang selama await izin: yang ini batal,
        // tidak menimpa task/engine pemenang (V3 double-start).
        guard micAuth, generation == dictationGeneration, !isRecording else { return false }

        let cleanLang = language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "id-ID" : language
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: cleanLang)) ?? self.fallbackRecognizer
        guard let recognizer, recognizer.isAvailable else {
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

        guard startCaptureSegment(with: recognizer, recreateEngine: true) else {
            stopDictation()
            return false
        }
        isRecording = true
        schedule50SecondRotation()
        return true
    }

    private func startCaptureSegment(with recognizer: SFSpeechRecognizer, recreateEngine: Bool) -> Bool {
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
                self.rotateRecognitionSegment(recreateEngine: false)
            }
        }
    }

    private func rotateRecognitionSegment(recreateEngine: Bool) {
        guard isRecording, let recognizer = activeRecognizer, recognizer.isAvailable else { return }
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
            request.append(buffer)
        }
    }

    func stopDictation() {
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
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }
}
