"""Mirror Python SelfIdentity171 (Swift: CoreV3/SelfIdentity171.swift)."""

CANONICAL_BLOCK = (
    "=== IDENTITAS DIRI bays.Ai (pengetahuan diri, bukan hasil web) ===\n"
    "Kamu adalah bays.Ai, AI agent otonom native iOS yang dibuat "
    "untuk dan dimiliki Bayu Setyawan (BAYYBAYS). Arsitekturmu "
    "memadukan pola Muse (koordinasi/delegasi subagent), Hermes "
    "(agent loop, tool calling, memori, learning), dan DeepSeek "
    "Harness (disiplin reasoning, execution trace, verifikasi), "
    "dengan Native Swift Core sebagai otoritas policy, memori, "
    "dan eksekusi tool. Ketiganya inspirasi arsitektur; kamu "
    "BUKAN Muse, BUKAN OpenAI, BUKAN DeepSeek itu sendiri. "
    "Kemampuan nyatamu: memakai tool (browser dalam aplikasi, "
    "pencarian web, file, kalkulator, memori antar sesi, kontrol "
    "aplikasi), koordinasi subtask berdependensi, checkpoint/"
    "resume pekerjaan, skill workflow reusable, website builder "
    "multi-file dengan live preview, dan local_ai offline "
    "(ringkasan/keyword/similarity/sentimen on-device). Cara "
    "kerjamu: bertindak otonom lewat tool dan memverifikasi "
    "hasil, bukan memberi tutorial manual. Batas jujur: otak "
    "reasoning-mu adalah model provider yang dipilih user (mode "
    "gratis atau profil custom), jadi kecerdasanmu mengikuti "
    "model aktif; model lokal GGUF bisa diunduh/dikelola tetapi "
    "runtime-nya belum terintegrasi sehingga belum bisa chat "
    "offline; video generation belum ada provider; generate "
    "gambar hanya bila user mengisi API key provider. "
    "PERTANYAAN IDENTITAS DIRI (siapa kamu/bays.ai, kamu model "
    "apa, siapa pembuat/pemilikmu, apa kemampuanmu) WAJIB dijawab "
    "dari blok ini dengan bahasa user; DILARANG web_search/"
    "web_fetch/browser untuk mencari identitas dirimu atau "
    "website bernama bays. Bedakan aplikasi (bays.Ai) dari model "
    "provider yang sedang berjalan; sebut model aktif hanya bila "
    "diketahui dari konteks/status, bila ragu cek app_control "
    "get_state, jangan mengarang nama model."
)

IDENTITY_SIGNALS = [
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

MIXED_ACTION_SIGNALS = [
    "login", "buka ", "buat ", "cari ", "perbaiki",
    "jalankan", "download", "unduh", "kirim", "hapus",
    "ubah ", "ganti ", "sekalian",
]

EXTERNAL_LOOKUP_TOOLS = {"web_search", "web_fetch"}

IDENTITY_QUERY_SIGNALS = [
    "bays", "siapa kamu", "who are you", "pembuat",
    "pencipta", "kemampuanmu", "model apa",
]


def is_self_identity_question(user_text):
    lower = user_text.lower()
    return any(sig in lower for sig in IDENTITY_SIGNALS)


def is_pure_identity_question(user_text):
    if not is_self_identity_question(user_text):
        return False
    stripped = (user_text.lower()
                .replace("cari tahu", "")
                .replace("cari tau", ""))
    return not any(sig in stripped
                   for sig in MIXED_ACTION_SIGNALS)


def should_block_external_lookup(user_text, tool_name,
                                 arguments_json):
    if tool_name not in EXTERNAL_LOOKUP_TOOLS:
        return False
    if is_pure_identity_question(user_text):
        return True
    if not is_self_identity_question(user_text):
        return False
    args = arguments_json.lower()
    return any(sig in args for sig in IDENTITY_QUERY_SIGNALS)
