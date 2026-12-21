import Foundation
import AVFoundation

/// Pemilik sesi audio bersama (ronde 9, V5).
/// Prioritas: voiceCall > dictation > speechTTS > keepAlive.
enum AudioSessionOwner: Int, CaseIterable {
    case keepAlive = 10
    case speechTTS = 20
    case dictation = 30
    case voiceCall = 40
}

/// Arbiter tunggal AVAudioSession (keputusan Carbon ronde 9).
/// Tiga layanan (VoiceCallEngine, SpeechService, BackgroundKeepAliveService)
/// diinisialisasi terpisah (AppStore vs App), jadi arbiter .shared.
/// Aturan:
/// - Hanya arbiter yang boleh setCategory/setActive.
/// - Dikte/TTS chat DITOLAK (bukan antre) selama voiceCall memegang sesi,
///   supaya tidak bicara/merekam menimpa panggilan atau sesudahnya.
/// - Kategori yang diterapkan = pemilik prioritas tertinggi yang aktif.
/// - setActive(false, .notifyOthersOnDeactivation) hanya bila tidak ada
///   pemilik tersisa. Pemilik wajib menghentikan engine/player/synthesizer
///   sendiri SEBELUM release (hindari isBusy).
/// - Saat pemilik tertinggi lepas dan keepAlive jadi teratas, handler
///   pemulihan dipanggil agar audio senyap dipastikan jalan lagi dari
///   keadaan player sebenarnya (bukan flag basi).
@MainActor
final class AudioSessionArbiter {
    static let shared = AudioSessionArbiter()

    private(set) var activeOwners: Set<AudioSessionOwner> = []
    /// RONDE52_ARBITER_RETRY: pemilik yang kategorinya BENAR-BENAR
    /// berhasil diterapkan; nil bila apply terakhir gagal/kosong.
    private var appliedOwner52: AudioSessionOwner?
    var keepAliveRecoveryHandler: (() -> Void)?
    /// RONDE36_C3_VOICECALL_PREEMPT: dipanggil sebelum claim voiceCall
    /// bila dikte/TTS chat masih memegang sesi, agar keduanya berhenti
    /// (bukan bicara/merekam menimpa panggilan + echo ke STT).
    var voiceCallPreemptHandler: (@MainActor () -> Void)?
    private var interruptionObserver54: NSObjectProtocol?
    private var mediaResetObserver54: NSObjectProtocol?

    init() {
        // RONDE54_AUDIO_INVALIDATE: interupsi/media-reset menonaktifkan
        // sesi di sistem; appliedOwner52 wajib gugur agar claim ulang
        // pemilik yang sama benar-benar setCategory/setActive lagi.
        interruptionObserver54 = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            guard type == .began else { return }
            Task { @MainActor in self?.invalidateApplied54() }
        }
        mediaResetObserver54 = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.invalidateApplied54() }
        }
    }

    /// RONDE54_AUDIO_INVALIDATE: tandai kategori belum diterapkan.
    func invalidateApplied54() {
        appliedOwner52 = nil
    }

    var topOwner: AudioSessionOwner? {
        activeOwners.max(by: { $0.rawValue < $1.rawValue })
    }

    func isHeld(by owner: AudioSessionOwner) -> Bool {
        activeOwners.contains(owner)
    }

    /// Minta sesi. Mengembalikan false bila ditolak (dikte/TTS saat
    /// panggilan suara aktif) atau pemilik teratas gagal menerapkan
    /// kategori (RONDE54) — pemanggil wajib batal/tidak menyalakan
    /// engine/player/synthesizer, bukan antre (RONDE101_CLAIM_GATE:
    /// semua situs claim voiceCall/keepAlive menghormati false).
    @discardableResult
    func claim(_ owner: AudioSessionOwner) -> Bool {
        if (owner == .dictation || owner == .speechTTS),
           activeOwners.contains(.voiceCall) {
            return false
        }
        if owner == .voiceCall,
           activeOwners.contains(.dictation)
            || activeOwners.contains(.speechTTS) {
            voiceCallPreemptHandler?() // RONDE36_C3_VOICECALL_PREEMPT
        }
        let wasTop = topOwner
        activeOwners.insert(owner)
        // RONDE52_ARBITER_RETRY: claim ulang pemilik teratas yang
        // apply-nya dulu gagal (interupsi) wajib mencoba lagi;
        // dulu top tidak berubah = tidak pernah diterapkan ulang.
        if topOwner != wasTop || wasTop == nil
            || (topOwner == owner && appliedOwner52 != owner) {
            // RONDE54_AUDIO_INVALIDATE: hasil apply jujur; pemilik
            // teratas yang gagal apply menerima false, bukan sukses
            // palsu. Pemilik bukan teratas tetap true (antre sah).
            let applied54 = applyTopCategory()
            if topOwner == owner { return applied54 }
        }
        return true
    }

    /// Lepas sesi. Pemanggil sudah menghentikan engine/player sendiri.
    func release(_ owner: AudioSessionOwner) {
        guard activeOwners.contains(owner) else { return }
        let wasTop = topOwner
        activeOwners.remove(owner)
        guard let top = topOwner else {
            appliedOwner52 = nil // RONDE52_ARBITER_RETRY
            try? AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        if top != wasTop {
            applyTopCategory()
            if top == .keepAlive {
                keepAliveRecoveryHandler?()
            }
        }
    }

    @discardableResult
    private func applyTopCategory() -> Bool {
        guard let top = topOwner else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            switch top {
            case .voiceCall:
                try session.setCategory(
                    .playAndRecord, mode: .voiceChat,
                    options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
            case .dictation:
                try session.setCategory(
                    .record, mode: .measurement,
                    options: [.duckOthers, .allowBluetooth])
            case .speechTTS:
                try session.setCategory(
                    .playback, mode: .spokenAudio, options: [.duckOthers])
            case .keepAlive:
                try session.setCategory(
                    .playback, mode: .default, options: [.mixWithOthers])
            }
            try session.setActive(true)
            appliedOwner52 = top // RONDE52_ARBITER_RETRY
            return true
        } catch {
            // Kategori gagal diterapkan (mis. interupsi sistem): pemilik
            // tetap tercatat; RONDE52_ARBITER_RETRY appliedOwner52=nil
            // agar claim ulang pemilik yang sama mencoba lagi. Jangan
            // deaktivasi sesi pemilik lain karena kegagalan ini.
            appliedOwner52 = nil
            return false
        }
    }
}

/// Gerbang tepat-sekali untuk kelanjutan playback (ronde 9, V1):
/// didFinish, didCancel, error decode, dan stop manual balapan —
/// hanya yang pertama yang menyelesaikan, sisanya diabaikan.
/// Mencegah await menggantung (stop tidak memicu didFinish) dan
/// double-resume.
@MainActor
final class SingleShotPlaybackGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isResolved = false

    func wait() async {
        if isResolved { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if isResolved {
                cont.resume()
            } else {
                continuation = cont
            }
        }
    }

    func resolve() {
        guard !isResolved else { return }
        isResolved = true
        continuation?.resume()
        continuation = nil
    }
}
