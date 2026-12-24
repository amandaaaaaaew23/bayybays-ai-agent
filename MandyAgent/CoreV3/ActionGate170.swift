import Foundation

// Ronde170 — bukti device: perintah aksi ("login github dengan
// browser") dijawab tutorial tanpa tool oleh model gratis mini,
// dan klaim "halaman login sudah terbuka" lolos tanpa eksekusi
// browser (claim gate hanya menandai URL). File ini kontrak murni:
// deteksi tugas aksi kompleks, routing model, dan verifikasi
// klaim aksi terhadap trace tool run ini.

enum ActionGate170 {

    // MARK: - Tugas aksi/kompleks

    static let complexDomains: Set<String> = [
        "browser", "discussion", "web_research",
        "workspace_device", "website", "coding",
        "research", "coordination",
    ]

    static let complexSignals: [String] = [
        "login", "sign in", "log in", "dengan browser",
        "pakai browser", "di browser", "buka browser",
        "buat website", "bangun website", "landing page",
        "perbaiki bug", "tulis kode", "buat aplikasi",
        "repository", "delegasikan", "subagent",
        "koordinasi", "teliti", "riset", "buat laporan",
        "bandingkan sumber", "rencana proyek",
    ]

    /// Tugas yang butuh otak kuat + tool nyata. Chat ringan
    /// (sapaan, tanya jawab pendek) bukan tugas kompleks.
    static func isComplexAction(domains: [String],
                                userText: String) -> Bool {
        if !Set(domains).intersection(complexDomains).isEmpty {
            return true
        }
        let lower = userText.lowercased()
        return complexSignals.contains { lower.contains($0) }
    }

    // MARK: - Routing model

    enum ModelRoute170: Equatable {
        case custom
        case free(reason: String)
    }

    /// Tugas aksi/kompleks tidak memakai model gratis kelas mini
    /// bila profil custom tersedia. Pin gratis eksplisit user
    /// dihormati. Custom tidak tersedia = tetap jalan gratis,
    /// alasannya dicatat pemanggil ke log/trace.
    static func modelRoute(isComplex: Bool,
                           customAvailable: Bool,
                           explicitFreePin: Bool) -> ModelRoute170 {
        guard isComplex else { return .free(reason: "chat-ringan") }
        if explicitFreePin {
            return .free(reason: "pin-gratis-eksplisit-user")
        }
        if customAvailable { return .custom }
        return .free(reason: "custom-tidak-tersedia")
    }

    // MARK: - Verifikasi klaim aksi

    struct ClaimRule170 {
        var kind: String
        var phrases: [String]
        var requiredToolPrefixes: [String]
    }

    static let claimRules: [ClaimRule170] = [
        ClaimRule170(
            kind: "browser",
            phrases: [
                "halaman login sudah terbuka",
                "halaman sudah terbuka", "sudah saya buka",
                "sudah dibuka", "berhasil dibuka",
                "browser sudah terbuka", "sudah terbuka:",
                "sudah login", "berhasil login",
                "login berhasil",
            ],
            requiredToolPrefixes: ["browser_"]),
        ClaimRule170(
            kind: "website",
            phrases: [
                "website sudah dibuat", "website sudah jadi",
                "landing page sudah", "preview sudah terbuka",
            ],
            requiredToolPrefixes: ["website_build"]),
        ClaimRule170(
            kind: "file",
            phrases: [
                "file sudah dibuat", "file sudah disimpan",
                "sudah saya simpan ke file",
                "dokumen sudah dibuat",
            ],
            requiredToolPrefixes: ["file_write", "website_build"]),
    ]

    /// Klaim aksi selesai yang tidak didukung eksekusi tool
    /// terkait di run ini. Nil = tidak ada klaim palsu.
    /// Negasi ("belum terbuka") bukan klaim selesai.
    static func unsupportedActionClaim(
        answer: String,
        executedToolNames: [String]
    ) -> String? {
        let lower = answer.lowercased()
        for rule in claimRules {
            let claimed = rule.phrases.contains {
                lower.contains($0)
            }
            guard claimed else { continue }
            let supported = executedToolNames.contains { name in
                rule.requiredToolPrefixes.contains {
                    name.hasPrefix($0)
                }
            }
            if !supported { return rule.kind }
        }
        return nil
    }

    /// Penanda jujur bila klaim palsu tetap muncul sesudah
    /// retry koreksi habis. Jawaban tidak ditulis ulang,
    /// hanya ditandai belum terbukti.
    static func honestMarker(kind: String) -> String {
        "\n\n⚠️ Catatan sistem: klaim aksi (\(kind)) di atas "
            + "belum terbukti — tidak ada eksekusi tool terkait "
            + "pada run ini."
    }
}
