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

    func startDictation(language: String) async -> Bool {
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
        guard let recognizer, recognizer.isAvailable else { return false }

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
            // Privasi ASR (#23): wajibkan pengenalan on-device bila didukung perangkat
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
                isUsingOnDeviceRecognition = true
            } else {
                req.requiresOnDeviceRecognition = false
                isUsingOnDeviceRecognition = false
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
