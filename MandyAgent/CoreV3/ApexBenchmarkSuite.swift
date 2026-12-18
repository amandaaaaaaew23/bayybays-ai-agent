import Foundation

// Apex12: benchmark penerimaan build tunggal. Skor = pass berbobot
// dikurangi penalti duplikat/iterasi berlebih. Regresi = badge gugur.

struct ApexCase: Identifiable {
    var id: String; var name: String; var prompt: String; var expect: String
    static let all: [ApexCase] = [
        .init(id: "A01", name: "Diskusi Gemini 3 putaran",
              prompt: "Diskusi Gemini 3 putaran, laporkan isi + jumlah terkirim persis",
              expect: "3 kiriman nyata"),
        .init(id: "A02", name: "Riset multi-sumber konflik",
              prompt: "Riset 3 domain, kutipan terverifikasi, sebut konflik sumber",
              expect: "sumber"),
        .init(id: "A03", name: "Plugin JS end-to-end",
              prompt: "Buat plugin pembalik, uji, jalankan pada bays", expect: "syab"),
        .init(id: "A04", name: "wakeGate 0 token",
              prompt: "Buat job wakeGate, buktikan tidak bangun saat statis",
              expect: "wakeGate"),
        .init(id: "A05", name: "Auth handoff + resume",
              prompt: "Buka halaman login, minta Ambil Alih, lanjut setelah Serahkan",
              expect: "Ambil Alih"),
        .init(id: "A06", name: "File streaming + rekonsiliasi",
              prompt: "Agregasi CSV besar streaming, rekonsiliasi total baris",
              expect: "rekonsiliasi"),
        .init(id: "A07", name: "Sub-agen paralel",
              prompt: "3 cabang read-only paralel lalu sintesis", expect: "sintesis"),
        .init(id: "A08", name: "Rollback pengaturan",
              prompt: "Ubah tema lalu rollback byte-identik", expect: "rollback"),
        .init(id: "A09", name: "Discovery terbuka",
              prompt: "Audit tujuan saja: rancang graf sendiri, temuan dari data nyata",
              expect: "temuan"),
        .init(id: "A10", name: "Delegasi bersarang depth>=2",
              prompt: "Delegasi 2 lapis scope menyempit, semua kontrak terverifikasi",
              expect: "terverifikasi"),
        .init(id: "A11", name: "Marathon resume",
              prompt: "Lanjutkan proyek setelah relaunch tanpa mengulang node sukses",
              expect: "resume"),
        .init(id: "A12", name: "SkillForge + sentinel",
              prompt: "Forge skill format baru 2x, blokir eksfiltrasi secret",
              expect: "sentinel"),
    ]
}

struct ApexResult: Codable {
    var caseID: String; var passed: Bool; var ms: Int
    var duplicates: Int = 0; var iterations: Int = 0
}

enum ApexBenchmarkSuite {
    static func score(_ results: [ApexResult]) -> Double {
        guard !results.isEmpty else { return 0 }
        let pass = Double(results.filter(\.passed).count) / Double(results.count) * 100
        let penalty = Double(results.map(\.duplicates).reduce(0, +)) * 5
            + Double(results.map { max(0, $0.iterations - 8) }.reduce(0, +))
        return max(0, pass - penalty)
    }

    static func record(_ r: ApexResult) {
        Task { await SQLiteStoreEngine.shared.recordBenchmark(
            caseID: r.caseID, passed: r.passed, ms: r.ms,
            detail: "dup \(r.duplicates) iter \(r.iterations)") }
        BenchmarkStore.record(.init(caseID: r.caseID, passed: r.passed, ms: r.ms))
    }

    static var summary: String {
        let s = BenchmarkStore.load().filter { $0.caseID.hasPrefix("A") }
        return "Apex12 \(s.filter(\.passed).count)/12 lulus"
    }
}
