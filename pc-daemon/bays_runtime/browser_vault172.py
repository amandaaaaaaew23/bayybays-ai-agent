"""Ronde172 mirror: validasi domain vault, mask, approval.

Mirror kontrak Swift BrowserVault172 — tanpa kredensial asli.
Domain harus persis; subdomain tidak mewarisi kredensial
domain induk (anti phishing/lookalike).
"""
from urllib.parse import urlparse


def is_valid_domain(domain):
    if not domain or len(domain) < 4 or len(domain) > 253:
        return False
    if "." not in domain or domain.startswith((".", "-")):
        return False
    if ".." in domain or "@" in domain or "_" in domain \
            or " " in domain:
        return False
    labels = domain.split(".")
    if len(labels) < 2 or len(labels[-1]) < 2 \
            or not labels[-1].isalpha():
        return False
    for label in labels:
        if not label or len(label) > 63:
            return False
        if label.startswith("-") or label.endswith("-"):
            return False
        if not all(c.isalnum() or c == "-" for c in label):
            return False
    return True


def normalize_domain(raw):
    s = (raw or "").strip().lower()
    if "://" in s:
        host = urlparse(s).hostname
        if not host:
            return None
        s = host.lower()
    s = s.split("/")[0].split(":")[0].rstrip(".")
    return s if is_valid_domain(s) else None


def host_matches(host, domain):
    return host is not None and normalize_domain(host) == domain


def masked_username(username):
    u = (username or "").strip()
    if len(u) <= 2:
        return "***"
    if "@" in u:
        local, _, rest = u.partition("@")
        return f"{local[:1]}***@{rest}"
    return f"{u[:1]}***{u[-1:]}"


def approval_decision(credential):
    """credential: dict|None -> no_credential|auto|needs_approval"""
    if not credential:
        return "no_credential"
    return "auto" if credential.get("auto_approve") \
        else "needs_approval"
