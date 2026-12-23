"""Ronde167 — mirror Python execution trace + output guard.

Semantik sama dengan MandyAgent/CoreV3/ExecutionTrace167.swift:
trace event aktual tersanitasi (tanpa isi prompt/secret/PII),
komponen yang tidak punya jalur nyata dicatat unavailable,
output guard JSON/kosong, circuit breaker per-tool.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass, field

COMPONENTS = ("native-core", "muse-coordination", "hermes-mobile",
              "deepseek-harness", "model-provider", "tool")


@dataclass
class TraceEvent:
    seq: int
    component: str
    status: str = "ok"
    tool_name: str = ""
    duration_ms: int = 0
    note: str = ""


@dataclass
class TraceRecorder:
    cap: int = 64
    events: list = field(default_factory=list)

    def reset(self):
        self.events.clear()

    def record(self, component, status="ok", tool_name="",
               duration_ms=0, note=""):
        assert component in COMPONENTS, component
        safe_tool = re.sub(r"[^A-Za-z0-9_-]", "", tool_name)[:48]
        event = TraceEvent(seq=len(self.events) + 1,
                           component=component,
                           status=status[:16], tool_name=safe_tool,
                           duration_ms=max(0, int(duration_ms)),
                           note=note[:64])
        if len(self.events) < self.cap:
            self.events.append(event)
        else:
            self.events[self.cap - 1] = event
        return event

    @property
    def count(self):
        return len(self.events)

    def summary(self, max_chars=900):
        parts = []
        for e in self.events:
            s = f"{e.seq}:{e.component}/{e.status}"
            if e.tool_name:
                s += f"/{e.tool_name}"
            if e.duration_ms > 0:
                s += f"[{e.duration_ms}ms]"
            if e.note:
                s += f"({e.note})"
            parts.append(s)
        out = "; ".join(parts)
        return out[:max_chars] + "…" if len(out) > max_chars else out

    def has_component(self, component):
        return any(e.component == component for e in self.events)


_JSON_MARKERS = ("hanya dengan json", "hanya json", "json saja",
                 "json valid", "tanpa teks lain", "only json",
                 "json only", "format json")


def wants_json_only(prompt: str) -> bool:
    p = prompt.lower()
    return "json" in p and any(m in p for m in _JSON_MARKERS)


def strip_code_fence(text: str) -> str:
    t = text.strip()
    if t.startswith("```"):
        nl = t.find("\n")
        if nl >= 0:
            t = t[nl + 1:]
        if t.endswith("```"):
            t = t[:-3]
        t = t.strip()
    return t


def is_valid_json_object(text: str) -> bool:
    t = strip_code_fence(text)
    if not t.startswith("{"):
        return False
    try:
        return isinstance(json.loads(t), dict)
    except (ValueError, TypeError):
        return False


def output_verdict(prompt: str, final_text: str,
                   json_retry_used: bool = False) -> str:
    """accept | retry-json | empty-final"""
    if not final_text.strip():
        return "empty-final"
    if wants_json_only(prompt) and not is_valid_json_object(final_text):
        return "accept" if json_retry_used else "retry-json"
    return "accept"


@dataclass
class ToolFailureBreaker:
    threshold: int = 3
    consecutive: dict = field(default_factory=dict)

    def record(self, tool_name: str, is_error: bool):
        self.consecutive[tool_name] = (
            self.consecutive.get(tool_name, 0) + 1 if is_error else 0)

    def is_tripped(self, tool_name: str) -> bool:
        return self.consecutive.get(tool_name, 0) >= self.threshold
