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

    // RONDE140_AUDIO_RESTORE_GATE: router/usage sudah ter-gate
    // ronde139, tetapi arbiter sesi audio bersama belum:
    // pemanggil voice/dikte/TTS ter-gate gate sempit ronde127/128
    // (fence+jurnal saja), claim kelanjutan tengah sesi
    // (beginListening/speak fallback/playAudioData/barge-in)
    // dan refresh keepAlive bisa mendarat di fase artefak
    // staging/rollback, lalu arbiter tetap setCategory/
    // setActive, claim voiceCall memicu preempt handler, dan
    // release yang jatuh ke keepAlive memicu recovery handler
    // yang menghidupkan audio senyap alasan dunia lama sebelum
    // purge138. Owner bocor juga tidak pernah dipurge: voiceCall
    // zombie memblokir dikte/TTS di dunia hasil restore. Gate =
    // fence + jurnal bundle + artefak staging/rollback/jurnal
    // Drive (gate recovery ronde51, sama ronde138/139).
    // Tantangan putaran-2: release/resolve/invalidateApplied =
    // pembersihan, selalu bebas; keepAlive yang sudah memegang
    // sesi adalah kontinuitas Remote Test ronde138 (claim ulang
    // diakui tanpa apply baru, purge138 memutuskan alasannya),
    // claim keepAlive baru saat fence ditolak; topOwner/isHeld
    // murni baca. Arbiter sinkron MainActor: tidak ada await,
    // jadi generasi/epoch tidak diperlukan.
    nonisolated static var restoreBlocked140: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    nonisolated static let restoreHeldText140 =
        "RESTORE_IN_PROGRESS_RONDE140: restore berjalan; sesi audio ditahan, periksa lagi sesudah restore selesai."

    /// RONDE140_AUDIO_RESTORE_GATE: owner voice/dikte/TTS bocor
    /// dibuang di kedua situs purge (Drive+bundle); keepAlive
    /// dipertahankan (kontinuitas Remote Test ronde138, alasan
    /// lain sudah dipurge138 dan refresh-nya melepas claim).
    /// appliedOwner52 yang tidak lagi sama dengan top digugurkan
    /// agar claim berikutnya sesudah restore menerapkan kategori
    /// yang benar (retry ronde52); tanpa pemilik tersisa sesi
    /// dinonaktifkan sebagai pembersihan.
    func purgeForRestore140() {
        activeOwners = activeOwners.intersection([.keepAlive])
        if topOwner == nil {
            appliedOwner52 = nil
            try? AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
        } else if appliedOwner52 != topOwner {
            appliedOwner52 = nil
        }
    }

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
        // RONDE140_AUDIO_RESTORE_GATE: claim baru/kelanjutan
        // voice/dikte/TTS di tengah restore ditolak terang
        // (false jujur ronde101, pemanggil batal) tanpa insert
        // owner, tanpa preempt handler, tanpa setCategory/
        // setActive dunia setengah-swap. Pengecualian tunggal:
        // keepAlive yang sudah memegang sesi diakui apa adanya
        // (kontinuitas Remote Test ronde138; menolaknya membuat
        // flag isSilentAudioPlaying desync dari player yang
        // memang masih jalan, purge138 yang menghentikannya
        // bila alasannya dunia lama).
        if Self.restoreBlocked140 {
            return owner == .keepAlive
                && activeOwners.contains(.keepAlive)
        }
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
            // RONDE140_AUDIO_RESTORE_GATE: release selalu bebas
            // (pembersihan), tetapi di tengah restore tidak
            // menerapkan kategori pemilik berikutnya dan tidak
            // memicu recovery keepAlive (audio senyap alasan
            // dunia lama tidak hidup lagi sebelum purge138);
            // appliedOwner52 digugurkan agar claim sesudah
            // restore menerapkan kategori top yang benar.
            if Self.restoreBlocked140 {
                appliedOwner52 = nil
            } else {
                applyTopCategory()
                if top == .keepAlive {
                    keepAliveRecoveryHandler?()
                }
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

/// RONDE140_AUDIO_RESTORE_GATE: resolve() adalah pembersihan
/// (mencegah await menggantung) dan selalu bebas; kelanjutan
/// sesudah wait() dijaga gate voice ronde127 + stillCurrent
/// pemanggilnya, jadi gate ini tidak digate sendiri.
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
