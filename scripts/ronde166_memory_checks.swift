// Ronde166 — cek logika murni perbaikan memory continuity.
// Dijalankan CI macOS dengan:
//   cat MandyAgent/CoreV3/MemoryContinuity165.swift \
//       scripts/ronde166_memory_checks.swift > /tmp/check.swift
//   swift /tmp/check.swift
// Gate password/base64 ada di PrivacyGate/SecretDetector161
// (tidak pure-standalone); buktinya compile + acceptance device.
// Ini membuktikan kontrak memori, BUKAN perilaku device/model.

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
let orchid = MC.Claim(
    text: "Nama proyek Bayu ORCHID165, aplikasi AI native Swift "
        + "dengan memory lintas sesi",
    category: .proyek, timestamp: now, privacy: "personal")

// M02/M03: personal ter-recall chat public rute custom,
// tidak ke gateway gratis.
check("M02 personal recall rute custom",
      MC.searchClaims([orchid], query: "nama proyek aplikasi AI",
                      chatPrivacy: "public",
                      sendingToFreeGateway: false, now: now)
          .first?.claim.text.contains("ORCHID165") == true)
check("M02 personal tidak ke gateway gratis",
      MC.searchClaims([orchid], query: "nama proyek ORCHID165",
                      chatPrivacy: "public",
                      sendingToFreeGateway: true, now: now).isEmpty)
check("M03 curated personal rute custom",
      MC.renderCuratedBlock([orchid], chatPrivacy: "public",
                            sendingToFreeGateway: false,
                            query: "teknologi ORCHID165")
          .contains("native Swift"))
check("M03 curated kosong gateway gratis",
      !MC.renderCuratedBlock([orchid], chatPrivacy: "public",
                             sendingToFreeGateway: true)
          .contains("ORCHID165"))

// M06: secret tetap terisolasi di semua rute non-terotorisasi.
let secret = MC.Claim(text: "Catatan rahasia proyek ORCHID165",
                      category: .proyek, timestamp: now,
                      privacy: "secret")
check("M06 secret tidak ter-recall personal",
      MC.searchClaims([secret], query: "catatan rahasia ORCHID165",
                      chatPrivacy: "personal",
                      sendingToFreeGateway: false, now: now).isEmpty)
check("M06 secret tidak di curated custom",
      !MC.renderCuratedBlock([secret], chatPrivacy: "public",
                             sendingToFreeGateway: false)
          .contains("rahasia"))

// M09: relevansi mengalahkan urutan terbaru.
let facts = [
    MC.Claim(text: "Kucing Bayu namanya Mochi165",
             category: .profil, timestamp: now, privacy: "personal"),
    MC.Claim(text: "Kota favorit Bayu Kyoto165",
             category: .profil, timestamp: now + 100,
             privacy: "personal"),
    MC.Claim(text: "Makanan favorit Bayu Rendang165",
             category: .preferensi, timestamp: now + 200,
             privacy: "personal"),
]
for (query, expect) in [("nama kucing saya", "Mochi165"),
                        ("kota favorit saya", "Kyoto165"),
                        ("makanan favorit saya", "Rendang165")] {
    check("M09 relevansi \(expect)",
          MC.searchClaims(facts, query: query, chatPrivacy: "public",
                          sendingToFreeGateway: false, now: now + 300)
              .first?.claim.text.contains(expect) == true)
}

// Curated: query relevan tidak terdesak keluar budget.
let filler = (0..<30).map { i in
    MC.Claim(text: "Fakta pengisi nomor \(i) tentang hal lain",
             category: .profil, timestamp: now + Double(i),
             privacy: "public")
}
check("curated query menang budget",
      MC.renderCuratedBlock(filler + [orchid], budgetChars: 400,
                            chatPrivacy: "public",
                            sendingToFreeGateway: false,
                            query: "nama proyek ORCHID165")
          .contains("ORCHID165"))

if failures > 0 {
    print("RONDE166 CHECKS FAILED: \(failures)")
} else {
    print("RONDE166 CHECKS OK")
}
