"""Mirror Python ActionGate170 (Swift: CoreV3/ActionGate170.swift)."""

COMPLEX_DOMAINS = {
    "browser", "discussion", "web_research", "workspace_device",
    "website", "coding", "research", "coordination",
}
COMPLEX_SIGNALS = [
    "login", "sign in", "log in", "dengan browser",
    "pakai browser", "di browser", "buka browser",
    "buat website", "bangun website", "landing page",
    "perbaiki bug", "tulis kode", "buat aplikasi",
    "repository", "delegasikan", "subagent", "koordinasi",
    "teliti", "riset", "buat laporan", "bandingkan sumber",
    "rencana proyek",
]
CLAIM_RULES = [
    ("browser",
     ["halaman login sudah terbuka", "halaman sudah terbuka",
      "sudah saya buka", "sudah dibuka", "berhasil dibuka",
      "browser sudah terbuka", "sudah terbuka:",
      "sudah login", "berhasil login", "login berhasil"],
     ["browser_"]),
    ("website",
     ["website sudah dibuat", "website sudah jadi",
      "landing page sudah", "preview sudah terbuka"],
     ["website_build"]),
    ("file",
     ["file sudah dibuat", "file sudah disimpan",
      "sudah saya simpan ke file", "dokumen sudah dibuat"],
     ["file_write", "website_build"]),
]


def is_complex_action(domains, user_text):
    if set(domains) & COMPLEX_DOMAINS:
        return True
    lower = user_text.lower()
    return any(sig in lower for sig in COMPLEX_SIGNALS)


def model_route(is_complex, custom_available, explicit_free_pin):
    if not is_complex:
        return ("free", "chat-ringan")
    if explicit_free_pin:
        return ("free", "pin-gratis-eksplisit-user")
    if custom_available:
        return ("custom", "")
    return ("free", "custom-tidak-tersedia")


def unsupported_action_claim(answer, executed_tool_names):
    lower = answer.lower()
    for kind, phrases, prefixes in CLAIM_RULES:
        if not any(p in lower for p in phrases):
            continue
        supported = any(
            name.startswith(prefix)
            for name in executed_tool_names
            for prefix in prefixes)
        if not supported:
            return kind
    return None
