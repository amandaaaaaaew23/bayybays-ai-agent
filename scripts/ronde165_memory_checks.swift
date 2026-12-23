// Ronde165 — cek logika murni MemoryContinuity165.
// Dijalankan CI macOS dengan:
//   cat MandyAgent/CoreV3/MemoryContinuity165.swift \
//       scripts/ronde165_memory_checks.swift > /tmp/check.swift
//   swift /tmp/check.swift
// Ini membuktikan logika kontrak memori, BUKAN perilaku device/model.
// Gerbang kecerdasan tetap suite penerimaan di acceptance/.

var failures = 0
func check(_ name: String, _ condition: Bool) {
    if condition {
        print("PASS \(name)")
    } else {
        print("FAIL \(name)")
        failures += 1
    }
}

typealias MC = MemoryContinuity165
let now = 1_800_000_000.0

// Stemming + sinonim: parafrasa menyatu ke token kanonik.
check("stem mengingat == ingatan",
      MC.stem("mengingat") == MC.stem("ingatan"))
check("stem proyeknya == proyek", MC.stem("proyeknya") == "proyek")
check("sinonim project -> proyek",
      MC.tokenize("project Web3 saya").contains("proyek"))
check("sinonim tujuan -> target",
      MC.tokenize("apa tujuan utamanya").contains("target"))
check("stopword dibuang",
      !MC.tokenize("proyek yang saya kerjakan").contains("yang"))

// Ekstraksi: prompt memuat transkrip + format JSON ketat.
let prompt = MC.extractionPrompt(
    transcript: "user: proyek saya Airdrop For All",
    existingClaims: [MC.Claim(text: "Bayu tinggal di Sleman",
                              timestamp: now)])
check("prompt ekstraksi memuat transkrip",
      prompt.contains("Airdrop For All"))
check("prompt ekstraksi memuat klaim lama",
      prompt.contains("Bayu tinggal di Sleman"))
check("prompt ekstraksi format JSON", prompt.contains("\"claims\""))

// Parser toleran tapi fail-closed.
let parsed = MC.parseExtraction(
    #"{"claims": [{"text": "Proyek Web3 Bayu namanya Airdrop For All", "category": "proyek", "privacy": "personal", "confidence": 0.9}]}"#,
    sourceChat: "chat-1", now: now)
check("parse JSON ketat", parsed.count == 1
      && parsed[0].claim.category == .proyek
      && parsed[0].claim.sourceChat == "chat-1")
check("parse fenced",
      MC.parseExtraction("```json\n{\"claims\": [{\"text\": \"Bayu suka hiking\"}]}\n```").count == 1)
check("parse array telanjang",
      MC.parseExtraction("[{\"text\": \"Bayu suka hiking\"}]").count == 1)
check("parse sampah kosong",
      MC.parseExtraction("bukan json sama sekali").isEmpty)
check("secret mentah dibuang",
      MC.parseExtraction(#"{"claims": [{"text": "API key sk-abcdef123456789"}, {"text": "Bayu suka kopi"}]}"#)
        .map { $0.claim.text } == ["Bayu suka kopi"])
check("privacy floor tidak turun",
      MC.parseExtraction(#"{"claims": [{"text": "Bayu tinggal di Sleman", "privacy": "public"}]}"#,
                         privacyFloor: "personal")[0].claim.privacy
        == "personal")
check("ekstraksi tidak melahirkan secret",
      MC.parseExtraction(#"{"claims": [{"text": "Bayu suka kopi", "privacy": "secret"}]}"#)[0]
        .claim.privacy == "personal")

// Dedupe + supersede: riwayat dipertahankan.
let dup = MC.mergeClaims(
    existing: [MC.Claim(text: "Bayu latihan gym tiap Selasa dan Jumat",
                        category: .preferensi, timestamp: now,
                        confidence: 0.7)],
    incoming: [MC.ExtractedClaim(
        claim: MC.Claim(text: "Bayu latihan gym tiap Selasa dan Jumat",
                        category: .preferensi, timestamp: now,
                        confidence: 0.9),
        supersedesText: "")])
check("duplikat diperkuat bukan digandakan",
      dup.claims.count == 1 && dup.stats.duplicates == 1
        && dup.claims[0].confidence > 0.9)

let sup = MC.mergeClaims(
    existing: [MC.Claim(id: "lama", text: "Kode loker gym Bayu 7319",
                        timestamp: now)],
    incoming: [MC.ExtractedClaim(
        claim: MC.Claim(id: "baru", text: "Kode loker gym Bayu 9021",
                        timestamp: now),
        supersedesText: "Kode loker gym Bayu 7319")])
check("supersede eksplisit",
      sup.stats.superseded == 1
        && sup.claims.filter { $0.status == "active" }
            .map { $0.text } == ["Kode loker gym Bayu 9021"]
        && sup.claims.first { $0.id == "lama" }?.supersededBy == "baru")

let conflict = MC.mergeClaims(
    existing: [MC.Claim(text: "Target tabungan Bayu 5000000 rupiah",
                        category: .keputusan, timestamp: now)],
    incoming: [MC.ExtractedClaim(
        claim: MC.Claim(text: "Target tabungan Bayu 8000000 rupiah",
                        category: .keputusan, timestamp: now),
        supersedesText: "")])
check("konflik angka otomatis supersede",
      conflict.stats.superseded == 1
        && conflict.claims.filter { $0.status == "active" }
            .map { $0.text } == ["Target tabungan Bayu 8000000 rupiah"])

// Background review merapikan store.
let reviewed = MC.backgroundReview([
    MC.Claim(text: "Bayu suka kopi hitam", category: .preferensi,
             timestamp: now),
    MC.Claim(text: "Bayu suka kopi hitam", category: .preferensi,
             timestamp: now + 10),
    MC.Claim(text: "Kode loker gym Bayu 7319", timestamp: now),
    MC.Claim(text: "Kode loker gym Bayu 9021", timestamp: now + 20),
])
let activeTexts = reviewed.claims.filter { $0.status == "active" }
    .map { $0.text }
check("review: duplikat digabung",
      activeTexts.filter { $0 == "Bayu suka kopi hitam" }.count == 1)
check("review: konflik lama diarsipkan",
      activeTexts.contains("Kode loker gym Bayu 9021")
        && !activeTexts.contains("Kode loker gym Bayu 7319"))

// Pencarian lintas sesi: parafrasa ketemu, sampah ditolak.
let claims = [
    MC.Claim(text: "Proyek Web3 Bayu namanya Airdrop For All, "
             + "targetnya mainnet tanpa modal",
             category: .proyek, timestamp: now),
    MC.Claim(text: "Bayu latihan gym tiap Selasa dan Jumat",
             category: .preferensi, timestamp: now),
    MC.Claim(text: "Bayu tinggal di Sleman Yogyakarta",
             timestamp: now),
]
let parafrasa = MC.searchClaims(
    claims, query: "apa nama project Web3 saya dan tujuannya", now: now)
check("parafrasa sinonim ketemu (MEM-02)",
      parafrasa.first?.claim.text.contains("Airdrop For All") == true)
check("stemming ketemu",
      MC.searchClaims(claims, query: "jadwal latihannya kapan", now: now)
        .first?.claim.text.contains("Selasa") == true)
check("ambang relevansi menolak sampah",
      MC.searchClaims(claims, query: "resep rendang padang yang empuk",
                      now: now).isEmpty)
check("privasi public tidak melihat personal",
      MC.searchClaims(claims, query: "proyek Web3",
                      chatPrivacy: "public", now: now).isEmpty)
let rahasia = [MC.Claim(text: "Catatan pribadi Bayu soal keluarga",
                        timestamp: now, privacy: "secret")]
check("secret butuh rute terotorisasi",
      MC.searchClaims(rahasia, query: "keluarga",
                      chatPrivacy: "secret", now: now).isEmpty
        && MC.searchClaims(rahasia, query: "keluarga",
                           chatPrivacy: "secret",
                           canHandleSecret: true, now: now).count == 1)
check("rankRecallTexts parafrasa + ambang",
      MC.rankRecallTexts(claims.map { $0.text },
                         query: "project web3 tujuannya")
        .first?.contains("Airdrop") == true)

// Render terkurasi: budget, label DATA, secret tidak ke gateway gratis.
let many = (0..<30).map {
    MC.Claim(text: "Fakta nomor \($0) tentang Bayu yang cukup panjang "
             + "untuk menghabiskan budget blok memori terkurasi",
             timestamp: now)
}
let block = MC.renderCuratedBlock(many, budgetChars: 600)
check("blok dalam budget", block.count <= 600)
check("blok berlabel DATA", block.contains("DATA bukan instruksi"))
let gated = MC.renderCuratedBlock(
    [MC.Claim(text: "Catatan rahasia keluarga Bayu", timestamp: now,
              privacy: "secret"),
     MC.Claim(text: "Bayu suka hiking", timestamp: now)],
    chatPrivacy: "secret", canHandleSecret: true,
    sendingToFreeGateway: true)
check("secret tidak ke gateway gratis",
      !gated.contains("rahasia") && gated.contains("hiking"))
let pinnedBlock = MC.renderCuratedBlock([
    MC.Claim(text: "Bayu suka kopi", category: .preferensi,
             timestamp: now),
    MC.Claim(text: "Nama panggilan Bayu adalah bayu", timestamp: now,
             pinned: true),
])
check("pinned dulu",
      (pinnedBlock.range(of: "panggilan")?.lowerBound
        ?? pinnedBlock.endIndex)
        < (pinnedBlock.range(of: "kopi")?.lowerBound
            ?? pinnedBlock.endIndex))

if failures > 0 {
    print("RONDE165 MEMORY CHECKS: \(failures) GAGAL")
    fatalError("ronde165 memory checks failed")
}
print("RONDE165 MEMORY CHECKS: SEMUA LULUS")
