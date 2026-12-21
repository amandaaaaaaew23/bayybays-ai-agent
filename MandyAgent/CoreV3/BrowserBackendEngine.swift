import Foundation
import Combine
import CryptoKit

// CoreV3 — Backend browser deterministik di atas BrowserDOMEngine/WKWebView.
// Lapisan ini TIDAK menyentuh WebKit: ia menjaga invarian yang selama ini
// jadi sumber bug — ref basi, klik tertutup overlay, stream belum selesai
// dibaca, auth wall diutak-atik, dan kiriman dobel tanpa bukti target.
// Semua keputusan di sini bisa diuji tanpa membuka halaman.

/// Hash FNV-1a deterministik (hashValue Swift teracak per-launch,
/// tidak boleh untuk kunci idempoten/digest persisten).
func v3Fnv1a(_ text: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 { hash ^= UInt64(byte); hash &*= 0x100000001b3 }
    return String(hash, radix: 16)
}
private func fnv1a(_ text: String) -> String { v3Fnv1a(text) }

// MARK: - Snapshot & ref ber-epoch

/// Satu elemen interaktif dari snapshot DOM. `ref` hanya sah pada `epoch`
/// snapshot asalnya; navigasi/mutasi besar menaikkan epoch dan ref lama
/// WAJIB ditolak (STALE_REF), bukan ditebak ulang.
struct V3SnapshotRef: Codable, Equatable, Identifiable {
    var ref: String                 // mis. "e12"
    var epoch: Int
    var role: String                // button | link | textbox | combobox | …
    var name: String                // accessible name / label terlihat
    var tag: String = ""
    var href: String? = nil
    var disabled: Bool = false
    var visible: Bool = true
    var x: Double = 0               // pusat elemen, koordinat viewport CSS px
    var y: Double = 0
    var width: Double = 0
    var height: Double = 0
    var id: String { "\(epoch):\(ref)" }
    var isActionable: Bool { visible && !disabled && width > 0 && height > 0 }
    var label: String { name.isEmpty ? "\(role) \(ref)" : "\(role) \"\(name)\"" }
}

enum V3PageBlocker: String, Codable {
    case none, authWall = "AUTH_WALL", authRequired = "AUTH_REQUIRED"
    case captcha = "CAPTCHA", paywall = "PAYWALL", overlay = "OVERLAY"
    var needsTakeover: Bool {
        self == .authWall || self == .authRequired || self == .captcha
    }
}

struct V3PageSnapshot: Codable, Equatable {
    var epoch: Int
    var url: String
    var title: String
    var refs: [V3SnapshotRef]
    var blocker: V3PageBlocker = .none
    var textDigest: String = ""     // hash ringkas teks terlihat (deteksi berubah)
    var capturedAt: Date = Date()

    func ref(_ id: String) -> V3SnapshotRef? { refs.first { $0.ref == id } }
    func refs(role: String) -> [V3SnapshotRef] {
        refs.filter { $0.role == role && $0.isActionable }
    }
    /// Cari ref by nama (case-insensitive, substring) untuk fallback terarah.
    func find(nameContains needle: String, role: String? = nil) -> V3SnapshotRef? {
        let n = needle.lowercased()
        return refs.first {
            $0.isActionable && $0.name.lowercased().contains(n)
                && (role == nil || $0.role == role)
        }
    }
    var host: String { URL(string: url)?.host?.lowercased() ?? "" }
}

// MARK: - Hit-test

struct V3HitTestResult: Equatable {
    var ref: String
    var hit: Bool
    var occludedBy: String? = nil   // deskripsi elemen penutup di titik pusat
    var detail: String {
        hit ? "hit-test lolos di pusat \(ref)"
            : "elemen \(ref) tertutup oleh \(occludedBy ?? "overlay tak dikenal")"
    }
}

enum V3HitTest {
    /// Keputusan hit-test dari hasil elementFromPoint di JS:
    /// lolos bila elemen teratas adalah target itu sendiri / keturunannya,
    /// atau overlay yang memang bagian dari target (label/ikon di dalam).
    static func evaluate(ref: V3SnapshotRef,
                         topElementRef: String?,
                         topDescription: String?,
                         topIsDescendantOfTarget: Bool) -> V3HitTestResult {
        if topIsDescendantOfTarget || topElementRef == ref.ref {
            return .init(ref: ref.ref, hit: true)
        }
        return .init(ref: ref.ref, hit: false,
                     occludedBy: topDescription ?? topElementRef)
    }

    /// Titik klik aman: pusat elemen, dijepit ke viewport agar tidak
    /// mengklik di luar layar pada elemen setengah terlihat.
    static func clickPoint(for ref: V3SnapshotRef,
                           viewportWidth: Double,
                           viewportHeight: Double) -> (x: Double, y: Double)? {
        guard ref.isActionable, viewportWidth > 0, viewportHeight > 0 else { return nil }
        let x = min(max(ref.x, 4), viewportWidth - 4)
        let y = min(max(ref.y, 4), viewportHeight - 4)
        // Pusat asli jauh di luar viewport = elemen belum ter-scroll; jangan klik.
        guard abs(x - ref.x) < ref.width, abs(y - ref.y) < ref.height else { return nil }
        return (x, y)
    }
}

// MARK: - Detektor stream (chat AI / SSE terlihat)

/// Menentukan balasan streaming sudah SELESAI atau masih jalan, dari
/// rangkaian probe teks. Selesai = teks stabil N probe berturut-turut
/// DAN tidak ada indikator mengetik. Membaca terlalu dini = jawaban buntung.
struct V3StreamDetector {
    var requiredStableProbes: Int = 3
    private(set) var lastText: String = ""
    private(set) var stableCount: Int = 0
    private(set) var probeCount: Int = 0
    private(set) var sawGrowth: Bool = false

    enum State: Equatable {
        case waiting            // belum ada teks
        case streaming          // teks masih bertambah / indikator aktif
        case settled(String)    // stabil: aman dibaca sebagai jawaban final
    }

    mutating func probe(text: String, typingIndicatorVisible: Bool) -> State {
        probeCount += 1
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .waiting }
        if trimmed != lastText {
            if trimmed.count > lastText.count { sawGrowth = true }
            lastText = trimmed
            stableCount = 0
            return .streaming
        }
        stableCount += 1
        if typingIndicatorVisible { return .streaming }
        // Tanpa pernah tumbuh (jawaban instan) cukup 2 probe stabil.
        let needed = sawGrowth ? requiredStableProbes : min(2, requiredStableProbes)
        return stableCount >= needed ? .settled(trimmed) : .streaming
    }

    mutating func reset() {
        lastText = ""; stableCount = 0; probeCount = 0; sawGrowth = false
    }
}

// MARK: - Auth wall

enum V3AuthWall {
    static let authHosts: Set<String> = [
        "accounts.google.com", "login.microsoftonline.com",
        "appleid.apple.com", "auth.openai.com", "claude.ai",
    ]
    static let authPathHints = ["login", "signin", "sign-in", "auth", "sso",
                                "oauth", "checkpoint", "challenge"]

    /// Klasifikasi blocker dari sinyal halaman. Password terlihat + jalur
    /// auth = AUTH_WALL eksplisit: langsung Ambil Alih, agent tidak boleh
    /// mengisi/mengklik form login (kredensial hanya oleh user).
    static func classify(url: String,
                         passwordFieldVisible: Bool,
                         captchaVisible: Bool,
                         paywallVisible: Bool = false) -> V3PageBlocker {
        if captchaVisible { return .captcha }
        let parsed = URL(string: url)
        let host = parsed?.host?.lowercased() ?? ""
        let path = (parsed?.path ?? "").lowercased()
        let authPath = authPathHints.contains { path.contains($0) }
        if authHosts.contains(host) && (authPath || passwordFieldVisible) {
            return .authWall
        }
        if passwordFieldVisible && authPath { return .authWall }
        if passwordFieldVisible { return .authRequired }
        if paywallVisible { return .paywall }
        return .none
    }

    static func takeoverMessage(blocker: V3PageBlocker, url: String) -> String {
        """
        ACTION_RESULT:
          ok: false
          error_code: \(blocker.rawValue)
          detail: "Halaman butuh login/verifikasi manusia di \(url). \
        Tekan Ambil Alih, selesaikan sendiri, lalu Serahkan untuk lanjut."
        """
    }
}

// MARK: - Jurnal kirim (anti-dobel) + expectedTargetURL

enum V3SubmitState: String, Codable {
    case reserved      // niat kirim tercatat, belum dieksekusi
    case submitted     // klik/Enter terlanjur jalan, bukti belum terverifikasi
    case verified      // bukti target cocok: kiriman nyata terhitung 1
    case rejected      // ditolak sebelum eksekusi (terminal)
    case unknown       // hasil tak diketahui: WAJIB verifikasi sebelum retry
}

struct V3SubmitEntry: Codable, Equatable, Identifiable {
    var id: String                  // kunci idempoten: hash target+isi
    var targetURL: String           // expectedTargetURL: tujuan yang dijanjikan
    // Ronde 30 A6: hanya hash isi yang disimpan, bukan prefix
    // plaintext. contentDigest lama hanya untuk decode jurnal lama
    // dan tidak pernah ditulis lagi (lihat Codable di bawah).
    var contentHash: String = ""
    var contentDigest: String = ""
    var state: V3SubmitState
    var attempts: Int = 0
    var observedURL: String? = nil
    var note: String = ""
    var updatedAt: Date = Date()
}

extension V3SubmitEntry {
    private enum CodingKeys: String, CodingKey {
        case id, targetURL, contentHash, contentDigest, state,
             attempts, observedURL, note, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        targetURL = try c.decode(String.self, forKey: .targetURL)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
        // Decode saja untuk kompatibilitas jurnal lama; tidak ditulis.
        contentDigest = try c.decodeIfPresent(String.self, forKey: .contentDigest) ?? ""
        state = try c.decode(V3SubmitState.self, forKey: .state)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        observedURL = try c.decodeIfPresent(String.self, forKey: .observedURL)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(targetURL, forKey: .targetURL)
        try c.encode(contentHash, forKey: .contentHash)
        // contentDigest sengaja tidak di-encode: plaintext lama mati di sini.
        try c.encode(state, forKey: .state)
        try c.encode(attempts, forKey: .attempts)
        try c.encodeIfPresent(observedURL, forKey: .observedURL)
        try c.encode(note, forKey: .note)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// Jurnal persisten kiriman browser (chat/post/form). Invarian:
/// 1 kunci idempoten = maks 1 kiriman terverifikasi; state unknown tidak
/// boleh di-retry sebelum diverifikasi ke halaman; verified butuh bukti
/// expectedTargetURL cocok host+jalur dengan URL teramati.
@MainActor
final class V3SubmitJournal: ObservableObject {
    static let shared = V3SubmitJournal()
    @Published private(set) var entries: [V3SubmitEntry] = []
    private var fileURL: URL {
        PersistenceStore.root.appendingPathComponent("v3_submit_journal.json")
    }
    private init() { load() }

    static func idempotencyKey(targetURL: String, content: String) -> String {
        let normalized = content
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        return "\(targetURL)|\(fnv1a(normalized))"
    }

    enum ReserveResult: Equatable {
        case reserved(V3SubmitEntry)
        case duplicateVerified(V3SubmitEntry)   // sudah terkirim: JANGAN kirim lagi
        case needsVerification(V3SubmitEntry)   // unknown/submitted: cek dulu
        // RONDE38_RESERVE_FENCE: restore berjalan; verdict dari state
        // pra-restore basi dan save akan di-drop fence. JANGAN kirim;
        // coba lagi sesudah restore selesai (tunda, bukan gagal terminal).
        case restoreFenced
        // RONDE38_RESERVE_FENCE: entry gagal tertulis persisten
        // (disk penuh/encode/fence balapan); kirim tanpa jurnal =
        // risiko dobel, jadi ditolak terang.
        case notPersisted
    }

    func reserve(targetURL: String, content: String) -> ReserveResult {
        guard !PersistenceStore.isRestoreFenced else { return .restoreFenced }
        let key = Self.idempotencyKey(targetURL: targetURL, content: content)
        var previous: V3SubmitEntry?
        if let existing = entries.first(where: { $0.id == key }) {
            previous = existing
            switch existing.state {
            case .verified: return .duplicateVerified(existing)
            case .submitted, .unknown, .reserved:
                return .needsVerification(existing)
            case .rejected:
                break   // penolakan lama tidak mengunci niat baru
            }
        }
        // RONDE39_CAP_TULIS_BACA: field jurnal dicap agar 200 entri
        // tidak menembus cap baca 8MB lalu jurnal idempotensi hilang.
        var entry = V3SubmitEntry(
            id: key,
            targetURL: PersistenceStore.capUTF8(targetURL, maxBytes: 8_192),
            contentHash: Self.contentHash(of: content),
            state: .reserved)
        entry.attempts = 1
        guard upsert(entry) else {
            // Kembalikan state memori persis seperti disk.
            entries.removeAll { $0.id == key }
            if let previous { entries.append(previous) }
            return .notPersisted
        }
        return .reserved(entry)
    }

    /// SHA256 hex isi kiriman; plaintext tidak masuk jurnal.
    static func contentHash(of content: String) -> String {
        SHA256.hash(data: Data(content.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func markSubmitted(id: String) { mutate(id) { $0.state = .submitted } }
    func markUnknown(id: String, note: String) {
        mutate(id) { $0.state = .unknown; $0.note = note }
    }
    func markRejected(id: String, note: String) {
        mutate(id) { $0.state = .rejected; $0.note = note }
    }

    /// Verifikasi bukti: URL teramati harus cocok expectedTargetURL
    /// (host sama, jalur sama/awalan) dan/atau isi kiriman terlihat di halaman.
    @discardableResult
    func verify(id: String, observedURL: String, pageText: String,
                sentContent: String) -> Bool {
        guard !PersistenceStore.isRestoreFenced else { return false } // RONDE38_RESERVE_FENCE
        guard let entry = entries.first(where: { $0.id == id }) else { return false }
        // Ronde 30 A6: verify hanya sah dari submitted/unknown.
        // reserved belum dieksekusi, rejected terminal, verified
        // sudah final: ketiganya tidak boleh diluluskan verify.
        guard entry.state == .submitted || entry.state == .unknown else {
            mutate(id) {
                $0.note = "VERIFY_STATE_FORBIDDEN: state=\(entry.state.rawValue)"
            }
            return false
        }
        let urlOK = BrowserBackendEngine.urlMatches(expected: entry.targetURL,
                                                    observed: observedURL)
        let needle = sentContent
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.count >= 4 }.prefix(6).joined(separator: " ")
        let contentOK = !needle.isEmpty
            && pageText.lowercased().contains(needle.lowercased())
        // Target root generik (path kosong/"/") cocok URL-nya di
        // halaman mana pun di host itu, jadi bukan bukti kiriman:
        // wajib contentOK walau state submitted.
        let targetPath = URL(string: entry.targetURL)?.path ?? ""
        let genericRoot = targetPath.isEmpty || targetPath == "/"
        let ok = urlOK && (contentOK || (entry.state == .submitted && !genericRoot))
        mutate(id) {
            $0.observedURL = observedURL
            $0.state = ok ? .verified : .unknown
            $0.note = ok ? "submitted_verified: true target=\(entry.targetURL)"
                         : "bukti belum cocok (urlOK=\(urlOK) contentOK=\(contentOK))"
        }
        return ok
    }

    var verifiedCount: Int { entries.filter { $0.state == .verified }.count }
    var unknownCount: Int { entries.filter { $0.state == .unknown }.count }

    private func mutate(_ id: String, _ change: (inout V3SubmitEntry) -> Void) {
        // RONDE38_RESERVE_FENCE: transisi saat fence hanya mengotori
        // memori lalu bangkit menimpa jurnal hasil restore.
        guard !PersistenceStore.isRestoreFenced,
              let i = entries.firstIndex(where: { $0.id == id }) else { return }
        let before = entries[i]
        change(&entries[i]); entries[i].updatedAt = Date()
        entries[i].note = PersistenceStore.capUTF8(entries[i].note, maxBytes: 1_024)
        entries[i].observedURL = entries[i].observedURL.map {
            PersistenceStore.capUTF8($0, maxBytes: 8_192)
        }
        entries[i].targetURL = PersistenceStore.capUTF8(entries[i].targetURL, maxBytes: 8_192)
        if !save() { entries[i] = before }
    }
    @discardableResult
    private func upsert(_ entry: V3SubmitEntry) -> Bool {
        // RONDE57_JOURNAL_EVICT_FINAL_ONLY: cap 200 dulu membuang
        // entri tertua apa pun state-nya — submitted/unknown yang
        // belum terverifikasi hilang = bukti anti-duplikat lenyap.
        // Sekarang hanya final (verified/rejected) tertua yang
        // dievict; semua pending + penuh = gagal terang tanpa
        // mutasi (reserve -> notPersisted, kirim ditolak).
        var next57 = entries.filter { $0.id != entry.id }
        next57.append(entry)
        while next57.count > 200 {
            guard let idx57 = next57.firstIndex(where: {
                $0.id != entry.id && ($0.state == .verified || $0.state == .rejected)
            }) else { return false }
            next57.remove(at: idx57)
        }
        entries = next57
        return save()
    }
    /// RONDE38_RESERVE_FENCE: sesudah swap restore Drive, jurnal di
    /// disk adalah milik data hasil restore; state memori pra-restore
    /// wajib dibuang agar save berikutnya tidak menimpanya.
    func reloadFromDisk() { load() }
    private func load() {
        guard let data = try? CappedFile.data(at: fileURL, maxBytes: CappedFile.smallJSONMaxBytes),
              // RONDE40_JSON_DEPTH: jurnal milik sendiri, cap kedalaman
              // persistence (bukan network) agar entri sah tidak gugur.
              let decoded = try? CappedJSON.decode([V3SubmitEntry].self, from: data,
                                                   maxDepth: JSONDepthGuard.persistenceMaxDepth)
        else { entries = []; return } // RONDE38_RESERVE_FENCE
        // Jurnal lama bisa membawa prefix plaintext di contentDigest:
        // buang saat load agar tidak pernah tersimpan ulang.
        entries = decoded.map { var e = $0; e.contentDigest = ""; return e }
    }
    @discardableResult
    private func save() -> Bool {
        guard let data = PersistenceStore.encodeCappedArray(
            entries, label: "submit_journal",
            maxBytes: CappedFile.smallJSONMaxBytes,
            requireAll: true) else { return false } // RONDE56_SUBMIT_JOURNAL_REQUIRE_ALL
        return PersistenceStore.saveDataReporting(
            data, to: fileURL, maxBytes: CappedFile.smallJSONMaxBytes) // RONDE37_DIRECT_WRITERS_FENCE
    }
}

// MARK: - Mesin backend (epoch, validasi ref, target URL)

@MainActor
final class BrowserBackendEngine: ObservableObject {
    static let shared = BrowserBackendEngine()
    static var summary: String { "snapshot epoch · jurnal kirim" }

    @Published private(set) var currentEpoch: Int = 0
    @Published private(set) var latest: V3PageSnapshot?
    private init() {}

    /// Daftarkan snapshot baru. Epoch naik bila URL berubah atau digest teks
    /// berubah material — ref snapshot lama otomatis basi.
    @discardableResult
    func registerSnapshot(url: String, title: String, refs: [V3SnapshotRef],
                          blocker: V3PageBlocker, textDigest: String) -> V3PageSnapshot {
        let materialChange = latest == nil
            || latest?.url != url
            || latest?.textDigest != textDigest
        if materialChange { currentEpoch += 1 }
        let stamped = refs.map { r -> V3SnapshotRef in
            var copy = r; copy.epoch = currentEpoch; return copy
        }
        let snap = V3PageSnapshot(epoch: currentEpoch, url: url, title: title,
                                  refs: stamped, blocker: blocker,
                                  textDigest: textDigest)
        latest = snap
        if blocker != .none {
            PhysicalAndSecurityGovernor.shared.markTainted()
        }
        return snap
    }

    enum RefVerdict: Equatable {
        case ok(V3SnapshotRef)
        case staleRef(detail: String)
        case notActionable(detail: String)
        case blockedByAuthWall(blocker: V3PageBlocker)
    }

    /// Gerbang sebelum klik/ketik by-ref: epoch cocok, elemen actionable,
    /// dan halaman tidak sedang auth wall (kecuali aksi Ambil Alih itu sendiri).
    func validate(refID: String, epoch: Int) -> RefVerdict {
        guard let snap = latest else {
            return .staleRef(detail: "belum ada snapshot; ambil snapshot dulu")
        }
        if snap.blocker.needsTakeover {
            return .blockedByAuthWall(blocker: snap.blocker)
        }
        guard epoch == snap.epoch, epoch == currentEpoch else {
            return .staleRef(detail: "ref epoch \(epoch) basi, epoch kini "
                             + "\(currentEpoch); ambil snapshot terbaru")
        }
        guard let ref = snap.ref(refID) else {
            return .staleRef(detail: "ref \(refID) tidak ada di snapshot epoch \(epoch)")
        }
        guard ref.isActionable else {
            return .notActionable(detail: "\(ref.label) tidak actionable "
                                  + "(visible=\(ref.visible) disabled=\(ref.disabled))")
        }
        return .ok(ref)
    }

    /// expectedTargetURL vs URL teramati: skema http/https, host sama
    /// (www. diabaikan), jalur sama atau turunan jalur yang diharapkan.
    nonisolated static func urlMatches(expected: String, observed: String) -> Bool {
        guard let e = URL(string: expected), let o = URL(string: observed),
              let eh = e.host?.lowercased(), let oh = o.host?.lowercased()
        else { return false }
        func bare(_ host: String) -> String {
            host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        guard bare(eh) == bare(oh) else { return false }
        let ep = e.path.isEmpty ? "/" : e.path
        let op = o.path.isEmpty ? "/" : o.path
        return op == ep || op.hasPrefix(ep.hasSuffix("/") ? ep : ep + "/")
            || ep == "/"
    }

    /// Digest teks terlihat untuk deteksi perubahan material antar-snapshot.
    nonisolated static func digest(of text: String) -> String {
        let normalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        return "\(normalized.count):\(fnv1a(normalized))"
    }

    // MARK: Self-check deterministik

    static func selfCheck() -> [EvidenceItem] {
        var ev: [EvidenceItem] = []
        ev.append(.init(label: "expectedTargetURL host+jalur",
                        detail: "www & subjalur diterima, host lain ditolak",
                        passed: urlMatches(expected: "https://example.com/chat",
                                           observed: "https://www.example.com/chat/123")
                            && !urlMatches(expected: "https://example.com/chat",
                                           observed: "https://evil.example/chat")))
        ev.append(.init(label: "Auth wall terdeteksi",
                        detail: V3AuthWall.classify(
                            url: "https://accounts.google.com/signin",
                            passwordFieldVisible: true,
                            captchaVisible: false).rawValue,
                        passed: V3AuthWall.classify(
                            url: "https://accounts.google.com/signin",
                            passwordFieldVisible: true,
                            captchaVisible: false) == .authWall))
        var detector = V3StreamDetector(requiredStableProbes: 3)
        _ = detector.probe(text: "Halo", typingIndicatorVisible: true)
        _ = detector.probe(text: "Halo dunia", typingIndicatorVisible: true)
        var state = detector.probe(text: "Halo dunia", typingIndicatorVisible: false)
        state = detector.probe(text: "Halo dunia", typingIndicatorVisible: false)
        let earlySettle = state == .settled("Halo dunia")
        state = detector.probe(text: "Halo dunia", typingIndicatorVisible: false)
        ev.append(.init(label: "Stream tidak dibaca dini",
                        detail: "settled hanya setelah 3 probe stabil",
                        passed: !earlySettle && state == .settled("Halo dunia")))
        let ref = V3SnapshotRef(ref: "e1", epoch: 1, role: "button",
                                name: "Kirim", x: 100, y: 100,
                                width: 80, height: 40)
        let occluded = V3HitTest.evaluate(ref: ref, topElementRef: nil,
                                          topDescription: "div cookie-banner",
                                          topIsDescendantOfTarget: false)
        ev.append(.init(label: "Hit-test overlay tertolak",
                        detail: occluded.detail, passed: !occluded.hit))
        return ev
    }
}
