import Foundation
import Observation
import AVFoundation
import Speech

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

    /// Callback ke AppStore untuk meminta jawaban model aktif secara streaming
    var askModelStreamHandler: ((String, @escaping @MainActor (String) -> Void) async -> String)?
    /// Callback opsional menyimpan turn suara ke thread chat aktif
    var appendTurnToChatHandler: ((String, String) -> Void)?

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
            if AVAudioSession.InterruptionType(rawValue: rawType) == .began {
                Task { @MainActor [weak self] in
                    guard let self, self.isCallActive else { return }
                    self.statusText = "Audio dijeda sistem (telepon/alarm)…"
                    self.stopAudioCapture()
                    self.stopAllPlayback()
                    self.expression = .idle
                }
            } else if AVAudioSession.InterruptionType(rawValue: rawType) == .ended {
                Task { @MainActor [weak self] in
                    guard let self, self.isCallActive else { return }
                    await self.beginListeningTurn()
                }
            }
        }
        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawReason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
            if AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable {
                Task { @MainActor [weak self] in
                    guard let self, self.isCallActive, self.expression == .listening else { return }
                    await self.beginListeningTurn()
                }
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

    func startCall(settings: AppSettings) async {
        latestSettings = settings
        currentConfig = settings.voiceCallConfig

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

        isCallActive = true
        startLipSyncTicker()
        await beginListeningTurn()
    }

    func endCall() {
        isCallActive = false
        silenceTimerTask?.cancel()
        activeTurnTask?.cancel()
        lipSyncTimerTask?.cancel()
        stopAudioCapture()
        stopAllPlayback()
        expression = .idle
        audioLevel = 0
        statusText = "Panggilan selesai"
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Barge-in: memutus bicara AI / proses saat ini dan langsung mendengarkan user.
    func bargeIn(settings: AppSettings? = nil) {
        if let settings {
            latestSettings = settings
            currentConfig = settings.voiceCallConfig
        }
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

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let input = engine.inputNode
            // Aktifkan hardware echo cancellation (AEC) pada mode .voiceChat
            try? input.setVoiceProcessingEnabled(true)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            let usingOnDeviceASR: Bool
            if let recognizer, recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
                usingOnDeviceASR = true
            } else {
                req.requiresOnDeviceRecognition = false
                usingOnDeviceASR = false
            }

            let wantPCM = currentConfig.sttMode != "onDevice"
            let collectorRef = pcmCollector
            Self.installCaptureTap(
                on: input,
                request: req,
                collectPCM: wantPCM,
                collector: collectorRef
            ) { [weak self] rmsLevel in
                Task { @MainActor [weak self] in
                    self?.handleMicRMS(rmsLevel)
                }
            }

            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            self.speechRequest = req
            self.expression = .listening
            if currentConfig.sttMode == "onDevice" && !usingOnDeviceASR {
                self.statusText = "Mendengarkan (Cloud Apple — bahasa belum ada on-device)…"
            } else {
                self.statusText = "Mendengarkan… (bicara sekarang)"
            }

            // Rotasi task ASR otomatis di detik ke-50 agar ucapan > 1 menit tidak diputus limit Apple
            asrRotationTask?.cancel()
            asrRotationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard let self, !Task.isCancelled, self.isCallActive,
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

            if let recognizer, recognizer.isAvailable {
                speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCallActive, self.expression == .listening else { return }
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
            statusText = "Gagal memulai mikrofon: \(error.localizedDescription)"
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
               let groqKey = Self.findGroqAPIKey(settings: self.latestSettings) {
                self.statusText = "Transkripsi Groq Whisper…"
                if let cloudText = try? await Self.transcribeWithGroqWhisper(wavData: recordedWAV, apiKey: groqKey, language: self.currentConfig.language),
                   !cloudText.isEmpty {
                    finalUserText = cloudText
                    sttLabel = "Groq Whisper"
                }
            } else if self.currentConfig.sttMode == "geminiAudio", !recordedWAV.isEmpty,
                      let geminiKey = Self.findGeminiAPIKey(settings: self.latestSettings) {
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

            let reply: String
            if let askHandler = self.askModelStreamHandler {
                reply = await askHandler(finalUserText) { [weak self] partial in
                    self?.assistantLiveText = partial
                }
            } else {
                reply = "Mesin model belum terhubung."
            }

            if Task.isCancelled || !self.isCallActive { return }
            let cleanReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            self.assistantLiveText = cleanReply
            self.turns.append(VoiceTurn(role: .assistant, text: cleanReply, modeUsed: self.currentConfig.ttsMode))

            if self.currentConfig.saveTranscriptToChat {
                self.appendTurnToChatHandler?(finalUserText, cleanReply)
            }

            await self.speakReplyAndResumeListening(cleanReply)
        }
    }

    // MARK: - Pembacaan Balasan (Cloud TTS atau AVSpeechSynthesizer) + Barge-In Mic Watch

    private func speakReplyAndResumeListening(_ text: String) async {
        guard isCallActive else { return }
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

        // Pasang pemantau mic ringan untuk voice barge-in bila diaktifkan
        if currentConfig.bargeInEnabled {
            startBargeInMicMonitor()
        }

        // Coba Cloud TTS bila dipilih & key tersedia; fallback mulus ke On-Device
        if currentConfig.ttsMode == "geminiTTS",
           let geminiKey = Self.findGeminiAPIKey(settings: latestSettings) {
            if let wavData = try? await Self.synthesizeWithGeminiTTS(
                text: String(spokenClean.prefix(1500)),
                apiKey: geminiKey,
                voiceName: currentConfig.cloudTTSVoice
            ), playAudioDataAndWait(wavData) {
                return
            }
        } else if currentConfig.ttsMode == "openAITTS",
                  let (baseURL, openAIKey) = Self.findOpenAICompatTTSKey(settings: latestSettings) {
            if let mp3Data = try? await Self.synthesizeWithOpenAITTS(
                text: String(spokenClean.prefix(1500)),
                baseURL: baseURL,
                apiKey: openAIKey,
                voiceName: currentConfig.cloudTTSVoice
            ), playAudioDataAndWait(mp3Data) {
                return
            }
        }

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

        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
        try? AVAudioSession.sharedInstance().setActive(true)
        speechPulseTarget = 0.55
        synthesizer.speak(utterance)
    }

    private func playAudioDataAndWait(_ data: Data) -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try AVAudioSession.sharedInstance().setActive(true)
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

    private func startBargeInMicMonitor() {
        guard audioEngine == nil else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        Self.installRMSOnlyTap(on: input) { [weak self] rms in
            Task { @MainActor [weak self] in
                self?.handleMicRMS(rms)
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
        audioPlayer?.stop()
        audioPlayer = nil
        speechPulseTarget = 0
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

    static func findGeminiAPIKey(settings: AppSettings) -> String? {
        for p in settings.profiles where p.kind == .gemini || p.baseURL.lowercased().contains("googleapis.com") {
            let k = KeychainStore.load(account: p.keychainAccount)
            if !k.isEmpty { return k }
        }
        return nil
    }

    static func findGroqAPIKey(settings: AppSettings) -> String? {
        for p in settings.profiles where p.baseURL.lowercased().contains("groq.com") {
            let k = KeychainStore.load(account: p.keychainAccount)
            if !k.isEmpty { return k }
        }
        return nil
    }

    static func findOpenAICompatTTSKey(settings: AppSettings) -> (String, String)? {
        let active = settings.activeProfile
        if active.kind == .openAI {
            let k = KeychainStore.load(account: active.keychainAccount)
            if !k.isEmpty && !active.baseURL.lowercased().contains("groq.com") && !active.baseURL.lowercased().contains("openrouter.ai") {
                return (active.baseURL, k)
            }
        }
        for p in settings.profiles where p.kind == .openAI && p.baseURL.lowercased().contains("api.openai.com") {
            let k = KeychainStore.load(account: p.keychainAccount)
            if !k.isEmpty { return (p.baseURL, k) }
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

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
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
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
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
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.first?["inlineData"] as? [String: Any],
              let b64 = inline["data"] as? String,
              let rawAudio = Data(base64Encoded: b64) else { return nil }

        let mime = (inline["mimeType"] as? String ?? "").lowercased()
        if mime.contains("wav") || rawAudio.starts(with: Data("RIFF".utf8)) {
            return rawAudio
        }
        // Gemini TTS mengembalikan raw PCM L16 24kHz mono -> bungkus header RIFF WAV 24000 Hz
        return PCM16MonoCollector.wrapPCM16AsWAV(pcmBytes: rawAudio, sampleRate: 24000)
    }

    private static func synthesizeWithOpenAITTS(text: String, baseURL: String, apiKey: String, voiceName: String) async throws -> Data? {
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
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0), !data.isEmpty else { return nil }
        return data
    }
}

extension VoiceCallEngine: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.speechPulseTarget = Double.random(in: 0.52...0.92)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.isCallActive, self.expression == .speaking else { return }
            await self.beginListeningTurn()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.isCallActive, self.expression == .speaking else { return }
            self.audioPlayer = nil
            await self.beginListeningTurn()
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
