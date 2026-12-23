"""Mirror murni ronde168: koordinasi, website, AI lokal.

Semantik sama dengan Swift CoordinationWebsite168.swift:
gelombang dependensi, paralel hanya tool read-only, slug/path
aman, ringkasan ekstraktif, keyword, kosinus leksikal.
"""
import math
import re

MAX_SUBTASKS = 5
READ_ONLY_TOOLS = {
    "calculator", "web_search", "web_fetch", "get_datetime",
    "file_list", "file_read", "device_info", "local_ai",
}
ALLOWED_EXTENSIONS = {"html", "css", "js", "json", "svg", "txt", "md"}
STOPWORDS = {
    "yang", "dan", "di", "ke", "dari", "untuk", "dengan", "ini",
    "itu", "adalah", "pada", "tidak", "akan", "juga", "atau",
    "dalam", "sebagai", "oleh", "telah", "dapat", "the", "a",
    "an", "and", "or", "of", "to", "in", "is", "are", "for",
    "with", "on", "that", "this", "it", "as",
}


def waves(subtasks):
    """Gelombang topologis; None bila siklus. subtasks: list
    dict dengan id + depends_on."""
    done = set()
    remaining = list(subtasks)
    result = []
    while remaining:
        wave = [s for s in remaining
                if all(d in done for d in s.get("depends_on", []))]
        if not wave:
            return None
        result.append(wave)
        done.update(s["id"] for s in wave)
        remaining = [s for s in remaining if s["id"] not in done]
    return result


def wave_is_parallel_safe(wave):
    return len(wave) > 1 and all(
        s.get("tool", "") in READ_ONLY_TOOLS for s in wave)


def slugify(raw):
    slug = ""
    for ch in raw.lower():
        if ch.isalnum():
            slug += ch
        elif slug and not slug.endswith("-"):
            slug += "-"
    slug = slug.strip("-")[:48]
    return slug or "website"


def is_safe_project_file(path):
    p = path.strip()
    if not p or p.startswith("/") or "\\" in p or "\0" in p:
        return False
    parts = p.split("/")
    if not 1 <= len(parts) <= 3:
        return False
    for part in parts:
        if part in (".", "..") or part.startswith("."):
            return False
        if not all(c.isalnum() or c in "-_." for c in part):
            return False
    ext = parts[-1].rsplit(".", 1)[-1].lower() if "." in parts[-1] else ""
    return ext in ALLOWED_EXTENSIONS


def content_words(text):
    return [w for w in re.split(r"[^a-z0-9]+", text.lower())
            if len(w) >= 3 and w not in STOPWORDS]


def split_sentences(text):
    parts = re.split(r"(?<=[.!?])\s+", text.strip())
    out = [p.strip() for p in parts if len(p.strip()) >= 12]
    return out or [text.strip()]


def extractive_summary(text, max_sentences=3):
    sentences = split_sentences(text)
    if len(sentences) <= max_sentences:
        return " ".join(sentences)
    freq = {}
    for s in sentences:
        for w in content_words(s):
            freq[w] = freq.get(w, 0) + 1
    scored = []
    for i, s in enumerate(sentences):
        words = content_words(s)
        score = (sum(freq[w] for w in words) / len(words)
                 if words else 0) + (0.5 if i == 0 else 0)
        scored.append((i, score))
    top = sorted(i for i, _ in sorted(
        scored, key=lambda x: -x[1])[:max(1, max_sentences)])
    return " ".join(sentences[i] for i in top)


def keywords(text, limit=8):
    freq = {}
    for w in content_words(text):
        freq[w] = freq.get(w, 0) + 1
    return [w for w, _ in sorted(
        freq.items(), key=lambda kv: (-kv[1], kv[0]))[:limit]]


def lexical_cosine(a, b):
    def vector(text):
        v = {}
        for w in content_words(text):
            v[w] = v.get(w, 0) + 1
        return v
    va, vb = vector(a), vector(b)
    if not va or not vb:
        return 0.0
    dot = sum(n * vb.get(w, 0) for w, n in va.items())
    na = math.sqrt(sum(n * n for n in va.values()))
    nb = math.sqrt(sum(n * n for n in vb.values()))
    return dot / (na * nb) if na and nb else 0.0
