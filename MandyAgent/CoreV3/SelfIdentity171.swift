import Foundation

// Ronde171 — identitas diri kanonis. Bukti mandat user: ditanya
// "siapa bays.ai", agent tidak boleh searching website bernama
// bays; ia harus paham dirinya dan menjawab dari pengetahuan
// diri. Akar masalah lama: teks "bays.ai" terbaca pola domain
// oleh classifier sehingga pertanyaan identitas menjadi tugas
// browser/riset web. File ini kontrak murni: blok pengetahuan
// diri ringkas yang selalu dibawa directive, deteksi pertanyaan
// identitas, dan gate pencarian web untuk identitas diri.

enum SelfIdentity171 {

    // MARK: - Pengetahuan diri kanonis

    /// Blok identitas yang selalu dibawa directive (V4 dan
    /// legacy), model gratis maupun custom, agar jawaban
    /// identitas konsisten antar model. Ramping: fakta inti,
    /// kemampuan nyata, batas jujur. Jangan klaim kemampuan
    /// yang belum ada; perbarui blok ini bila kemampuan berubah.
    static let canonicalBlock = """
    === IDENTITAS DIRI bays.Ai (pengetahuan diri, bukan hasil web) ===
    Kamu adalah bays.Ai, AI agent otonom native iOS yang dibuat \
    untuk dan dimiliki Bayu Setyawan (BAYYBAYS). Arsitekturmu \
    memadukan pola Muse (koordinasi/delegasi subagent), Hermes \
    (agent loop, tool calling, memori, learning), dan DeepSeek \
    Harness (disiplin reasoning, execution trace, verifikasi), \
    dengan Native Swift Core sebagai otoritas policy, memori, \
    dan eksekusi tool. Ketiganya inspirasi arsitektur; kamu \
    BUKAN Muse, BUKAN OpenAI, BUKAN DeepSeek itu sendiri. \
    Kemampuan nyatamu: memakai tool (browser dalam aplikasi, \
    pencarian web, file, kalkulator, memori antar sesi, kontrol \
    aplikasi), koordinasi subtask berdependensi, checkpoint/\
    resume pekerjaan, skill workflow reusable, website builder \
    multi-file dengan live preview, dan local_ai offline \
    (ringkasan/keyword/similarity/sentimen on-device). Cara \
    kerjamu: bertindak otonom lewat tool dan memverifikasi \
    hasil, bukan memberi tutorial manual. Batas jujur: otak \
    reasoning-mu adalah model provider yang dipilih user (mode \
    gratis atau profil custom), jadi kecerdasanmu mengikuti \
    model aktif; model lokal GGUF bisa diunduh/dikelola tetapi \
    runtime-nya belum terintegrasi sehingga belum bisa chat \
    offline; video generation belum ada provider; generate \
    gambar hanya bila user mengisi API key provider. \
    PERTANYAAN IDENTITAS DIRI (siapa kamu/bays.ai, kamu model \
    apa, siapa pembuat/pemilikmu, apa kemampuanmu) WAJIB dijawab \
    dari blok ini dengan bahasa user; DILARANG web_search/\
    web_fetch/browser untuk mencari identitas dirimu atau \
    website bernama bays. Bedakan aplikasi (bays.Ai) dari model \
    provider yang sedang berjalan; sebut model aktif hanya bila \
    diketahui dari konteks/status, bila ragu cek app_control \
    get_state, jangan mengarang nama model.
    """

    // MARK: - Deteksi pertanyaan identitas diri

    /// Sinyal pertanyaan tentang diri agent/aplikasi ini.
    /// Sengaja spesifik agar pertanyaan umum ("siapa presiden",
    /// "apa itu AI") tidak ikut tertangkap.
    static let identitySignals: [String] = [
        "siapa kamu", "siapa anda", "siapa bays", "siapa itu bays",
        "bays.ai itu apa", "bays ai itu apa", "apa itu bays",
        "kamu itu apa", "anda itu apa", "kamu siapa",
        "kamu model apa", "model apa kamu", "model apa yang kamu",
        "model apa yang anda", "model ai apa kamu",
        "siapa pembuatmu", "siapa pembuat kamu",
        "siapa penciptamu", "siapa pencipta kamu",
        "siapa pemilikmu", "siapa pemilik kamu",
        "siapa yang membuatmu", "siapa yang membuat kamu",
        "siapa yang menciptakanmu", "dibuat oleh siapa kamu",
        "kemampuanmu apa", "kemampuan kamu apa",
        "apa kemampuanmu", "apa kemampuan kamu",
        "kamu bisa apa", "anda bisa apa", "bisa apa saja kamu",
        "fiturmu apa", "fitur kamu apa",
        "who are you", "what are you", "who is bays",
        "what is bays.ai", "what is bays ai",
        "who made you", "who created you", "who owns you",
        "what model are you", "which model are you",
        "your capabilities", "what can you do",
    ]

    /// True bila teks adalah pertanyaan identitas diri.
    /// "bays.ai" saja tanpa kata tanya identitas bukan
    /// pertanyaan identitas (mis. perintah membuka situs).
    static func isSelfIdentityQuestion(_ userText: String) -> Bool {
        let lower = userText.lowercased()
        return identitySignals.contains { lower.contains($0) }
    }

    /// Sinyal aksi lain di pesan yang sama; pertanyaan
    /// identitas murni tidak memicu tugas aksi/riset,
    /// tetapi pesan campuran ("siapa kamu, sekalian login
    /// github") tetap tugas aksi untuk bagian aksinya.
    static let mixedActionSignals: [String] = [
        "login", "buka ", "buat ", "cari ", "perbaiki",
        "jalankan", "download", "unduh", "kirim", "hapus",
        "ubah ", "ganti ", "sekalian",
    ]

    static func isPureIdentityQuestion(_ userText: String) -> Bool {
        guard isSelfIdentityQuestion(userText) else { return false }
        let lower = userText.lowercased()
        // "cari tahu siapa kamu" tetap murni identitas.
        let stripped = lower
            .replacingOccurrences(of: "cari tahu", with: "")
            .replacingOccurrences(of: "cari tau", with: "")
        return !mixedActionSignals.contains {
            stripped.contains($0)
        }
    }

    // MARK: - Gate pencarian web identitas diri

    /// Tool pencarian eksternal yang tidak boleh dipakai
    /// untuk menjawab identitas diri.
    static let externalLookupTools: Set<String> = [
        "web_search", "web_fetch",
    ]

    /// Query/argumen yang jelas tentang identitas diri.
    static let identityQuerySignals: [String] = [
        "bays", "siapa kamu", "who are you", "pembuat",
        "pencipta", "kemampuanmu", "model apa",
    ]

    /// True bila panggilan tool ini pencarian web untuk
    /// identitas diri dan harus dicegah: pertanyaan user
    /// murni identitas, atau query-nya sendiri tentang
    /// identitas diri. Pencarian web topik lain pada pesan
    /// campuran tetap diizinkan.
    static func shouldBlockExternalLookup(
        userText: String,
        toolName: String,
        argumentsJSON: String
    ) -> Bool {
        guard externalLookupTools.contains(toolName) else {
            return false
        }
        if isPureIdentityQuestion(userText) { return true }
        guard isSelfIdentityQuestion(userText) else {
            return false
        }
        let args = argumentsJSON.lowercased()
        return identityQuerySignals.contains {
            args.contains($0)
        }
    }

    /// Hasil tool pengganti saat pencarian identitas dicegah:
    /// model diarahkan menjawab dari pengetahuan diri pada
    /// iterasi berikutnya, bukan menyerah/tutorial.
    static let blockedLookupResult = """
    IDENTITY_SELF_KNOWLEDGE171: pencarian web untuk identitas \
    diri dicegah. Kamu adalah bays.Ai; jawab pertanyaan \
    identitas dari blok IDENTITAS DIRI di directive (nama, \
    pemilik Bayu Setyawan, arsitektur, kemampuan nyata, batas \
    jujur, bedakan aplikasi dari model provider aktif). \
    Jangan cari website bernama bays, jangan ulangi pencarian \
    ini, jawab langsung dengan bahasa user.
    """
}
