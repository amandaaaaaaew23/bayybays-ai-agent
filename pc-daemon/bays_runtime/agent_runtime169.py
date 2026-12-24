"""Mirror murni ronde169: checkpoint/resume, history+learning,
skill reusable, katalog tool. Semantik sama dengan Swift
AgentRuntime169.swift (tanpa IO workspace)."""
import re

MAX_CHECKPOINTS = 10
MAX_HISTORY = 50
MAX_SKILLS = 30
CORE_TOOLS = [
    "get_datetime", "web_search", "web_fetch", "memory",
    "calculator", "app_control", "app_knowledge", "agent_plan",
    "file_list", "file_read", "file_write", "website_build",
    "local_ai", "agent_checkpoint", "agent_skill", "tool_catalog",
]


def pending_subtasks(checkpoint):
    """Subtask belum done; dependensi done dianggap terpenuhi."""
    done = {s["id"] for s in checkpoint["subtasks"]
            if s.get("status") == "done"}
    out = []
    for s in checkpoint["subtasks"]:
        if s.get("status") == "done":
            continue
        item = dict(s)
        item["depends_on"] = [d for d in s.get("depends_on", [])
                              if d not in done]
        out.append(item)
    return out


def is_complete(checkpoint):
    subs = checkpoint["subtasks"]
    return bool(subs) and all(s.get("status") == "done"
                              for s in subs)


def latest_incomplete(checkpoints):
    for cp in sorted(checkpoints,
                     key=lambda c: -c.get("updated_at", 0)):
        if not is_complete(cp):
            return cp
    return None


def cap_history(entries):
    return entries[-MAX_HISTORY:]


def lessons_block(history, max_chars=600):
    counts = {}
    for e in history:
        if e.get("fail_count", 0) > 0 and e.get("error_summary"):
            key = e["error_summary"][:80]
            counts[key] = counts.get(key, 0) + 1
    if not counts:
        return ""
    top = sorted(counts.items(), key=lambda kv: -kv[1])[:3]
    lines = ["Pelajaran eksekusi sebelumnya "
             "(hindari mengulang kegagalan yang sama):"]
    lines += [f"- {count}x gagal: {err}" for err, count in top]
    return "\n".join(lines)[:max_chars]


def valid_skill_name(raw):
    name = (raw or "").strip().lower()
    if 2 <= len(name) <= 48 and re.fullmatch(
            r"[a-z0-9_-]+", name):
        return name
    return None


def catalog_filter(specs, query=""):
    q = (query or "").lower()
    if not q:
        return list(specs)
    return [s for s in specs
            if q in s["name"]
            or q in s.get("label", "").lower()
            or q in s.get("description", "").lower()]
