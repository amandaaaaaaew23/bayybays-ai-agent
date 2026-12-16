import Foundation
import Observation
import AVFoundation
import Speech

@Observable
@MainActor
final class SpeechService: NSObject {
    var isRecording = false
    var transcript = ""
    var isSpeaking = false
    var speakingMessageID: UUID?

    private let synthesizer = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer()
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: String, rate: Double, messageID: UUID? = nil) {
        stopSpeaking()
        let clean = text
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " blok kode ", options: .regularExpression)
            .replacingOccurrences(of: "[#*_>`]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        utterance.rate = Float(rate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        speakingMessageID = messageID
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
        speakingMessageID = nil
    }

    func startDictation(language: String) async -> Bool {
        if isRecording || audioEngine != nil { stopDictation() }
        let speechAuth = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
        guard speechAuth else { return false }
        let micAuth = await AVAudioApplication.requestRecordPermission()
        guard micAuth else { return false }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) ?? self.recognizer
        guard let recognizer, recognizer.isAvailable else { return false }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = false }

            let input = engine.inputNode
            Self.installAudioTap(on: input, request: req)
            engine.prepare()
            try engine.start()

            audioEngine = engine
            request = req
            transcript = ""
            isRecording = true
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    if let result { self?.transcript = result.bestTranscription.formattedString }
                    if error != nil || (result?.isFinal ?? false) { self?.stopDictation() }
                }
            }
            return true
        } catch {
            stopDictation()
            return false
        }
    }

    /// Helper nonisolated agar closure tap berjalan aman di realtime audio thread tanpa assert MainActor.
    nonisolated private static func installAudioTap(on input: AVAudioInputNode,
                                                    request: SFSpeechAudioBufferRecognitionRequest) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            request.append(buffer)
        }
    }

    func stopDictation() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        audioEngine = nil
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.speakingMessageID = nil
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.speakingMessageID = nil
        }
    }
}
