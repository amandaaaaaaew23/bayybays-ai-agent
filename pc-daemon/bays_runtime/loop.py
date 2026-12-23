"""Agent loop model-led (pola Hermes) di atas session log (pola dsh).

Sengaja TIDAK ada classifier keyword, planner template, atau routing
cabang di sini: model yang memutuskan langkah berikutnya, kode hanya
menjaga budget, izin (lewat ToolPipeline), dan pencatatan. Satu model
dipin per run; fallback hanya bila provider gagal dan selalu dicatat.
"""
from __future__ import annotations

import re
from pathlib import Path
from typing import Callable, Optional, Union

from .memory165 import ClaimStore, extraction_prompt, parse_extraction
from .session_log import SessionLog, format_tool_result
from .tools import ToolPipeline, ToolRegistry


class ProviderError(Exception):
    """Kegagalan provider model (jaringan, rate limit, 5xx, ...)."""


def estimate_tokens(messages: list[dict]) -> int:
    """Estimasi kasar token: total char konten / 4."""
    chars = sum(len(str(m.get("content", ""))) for m in messages)
    return chars // 4 + 1


def compact_messages(messages: list[dict], max_tokens: int) -> list[dict]:
    """Padatkan riwayat: pertahankan pesan pertama + ekor, ringkas tengah.

    Ringkasan tengah bersifat ekstraktif (satu baris per pesan) — cukup
    untuk menjaga konteks tanpa panggilan model tambahan.
    """
    if estimate_tokens(messages) <= max_tokens or len(messages) <= 3:
        return list(messages)
    head, rest = messages[:1], messages[1:]
    # Ambil ekor terbesar yang masih muat bersama head + ringkasan.
    tail: list[dict] = []
    for msg in reversed(rest):
        candidate = head + [msg] + tail
        if estimate_tokens(candidate) > max_tokens and tail:
            break
        tail.insert(0, msg)
    middle = rest[: len(rest) - len(tail)]
    if not middle:
        return list(messages)
    lines = [f"[{len(middle)} pesan sebelumnya diringkas]"]
    for msg in middle:
        snippet = " ".join(str(msg.get("content", "")).split())[:120]
        lines.append(f"- {msg.get('role', '?')}: {snippet}")
    summary = {"role": "system", "content": "\n".join(lines)}
    return head + [summary] + tail


# ----------------------------------------------------------------------
# Skills: indeks di prompt, isi penuh on-demand
# ----------------------------------------------------------------------

def _parse_skill_md(text: str, fallback_name: str) -> tuple[str, str]:
    name, description = fallback_name, ""
    if text.startswith("---"):
        end = text.find("\n---", 3)
        if end != -1:
            for line in text[3:end].splitlines():
                if line.startswith("name:"):
                    name = line.split(":", 1)[1].strip() or name
                elif line.startswith("description:"):
                    description = line.split(":", 1)[1].strip()
            text = text[end + 4:]
    if not description:
        for line in text.splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("#"):
                description = stripped
                break
    return name, description


def load_skill_index(skills_dir: Union[str, Path]) -> list[dict]:
    """Indeks skill dari ``skills/*/SKILL.md``: nama + deskripsi saja."""
    base = Path(skills_dir)
    index = []
    if not base.is_dir():
        return index
    for skill_md in sorted(base.glob("*/SKILL.md")):
        name, description = _parse_skill_md(
            skill_md.read_text(encoding="utf-8"), skill_md.parent.name
        )
        index.append({"name": name, "description": description,
                      "path": str(skill_md)})
    return index


def load_skill(skills_dir: Union[str, Path], name: str) -> str:
    """Isi penuh satu SKILL.md. Nama tidak boleh mengandung path."""
    if not re.fullmatch(r"[A-Za-z0-9._-]+", name) or name in (".", ".."):
        raise ValueError(f"nama skill tidak valid: {name}")
    skill_md = Path(skills_dir) / name / "SKILL.md"
    if not skill_md.is_file():
        # Nama di frontmatter bisa beda dari nama folder: cari di indeks.
        for entry in load_skill_index(skills_dir):
            if entry["name"] == name:
                skill_md = Path(entry["path"])
                break
        else:
            raise FileNotFoundError(f"skill tidak ditemukan: {name}")
    return skill_md.read_text(encoding="utf-8")


# ----------------------------------------------------------------------
# Loop
# ----------------------------------------------------------------------

class AgentLoop:
    """Satu loop, satu model ter-pin, satu session log.

    ``llm(messages, tools) -> {"content": str, "tool_calls": [...]}``
    di mana tiap tool_call berbentuk ``{"name": ..., "args": {...}}``.
    """

    def __init__(
        self,
        llm: Callable,
        pipeline: ToolPipeline,
        session_log: Optional[SessionLog] = None,
        *,
        model_id: str = "unknown",
        fallback_llm: Optional[Callable] = None,
        fallback_model_id: Optional[str] = None,
        max_iterations: int = 25,
        system_prompt: str = "",
        toolset: Optional[str] = "core",
        max_context_tokens: Optional[int] = None,
        memory_store: Optional[ClaimStore] = None,
        extractor_llm: Optional[Callable] = None,
        chat_id: str = "",
        chat_privacy: str = "personal",
    ):
        self.llm = llm
        self.pipeline = pipeline
        self.log = session_log or SessionLog()
        self.model_id = model_id
        self.fallback_llm = fallback_llm
        self.fallback_model_id = fallback_model_id or "fallback"
        self.max_iterations = max(1, max_iterations)
        self.system_prompt = system_prompt
        self.toolset = toolset
        self.max_context_tokens = max_context_tokens
        # Ronde165: memori antar sesi. Blok terkurasi dibawa ke chat
        # baru; review pass ekstraksi jalan sesudah run selesai.
        self.memory_store = memory_store
        self.extractor_llm = extractor_llm
        self.chat_id = chat_id
        self.chat_privacy = chat_privacy

    @property
    def registry(self) -> ToolRegistry:
        return self.pipeline.registry

    def run(self, user_message: str) -> dict:
        active_llm, active_model = self.llm, self.model_id
        fallback_used = False
        self.log.append("run/start", {"model_id": active_model,
                                      "toolset": self.toolset})
        self.log.append("user/message", {"content": user_message})
        tool_results: list[dict] = []
        content = ""
        iterations = 0

        for iterations in range(1, self.max_iterations + 1):
            messages = self._build_messages()
            tools = self.registry.specs(self.toolset)
            try:
                response = active_llm(messages, tools)
            except ProviderError as exc:
                if fallback_used or self.fallback_llm is None:
                    self.log.append("run/error", {"error": str(exc),
                                                  "model_id": active_model})
                    raise
                # Fallback adalah keputusan tercatat, bukan diam-diam.
                self.log.append("provider/fallback", {
                    "from_model": active_model,
                    "to_model": self.fallback_model_id,
                    "reason": str(exc),
                })
                active_llm, active_model = self.fallback_llm, self.fallback_model_id
                fallback_used = True
                response = active_llm(messages, tools)

            content = response.get("content", "") or ""
            tool_calls = response.get("tool_calls") or []
            self.log.append("assistant/message",
                            {"content": content, "tool_calls": tool_calls})
            if not tool_calls:
                self.log.append("run/end", {"model_id": active_model,
                                            "iterations": iterations,
                                            "fallback_used": fallback_used})
                self._memory_review165(user_message, content)
                return {"content": content, "iterations": iterations,
                        "tool_results": tool_results, "model_id": active_model,
                        "fallback_used": fallback_used,
                        "stopped_reason": "done"}

            for call in tool_calls:
                result = self.pipeline.execute(
                    call.get("name", ""), call.get("args") or {},
                    context={"model_id": active_model},
                )
                payload = {"name": call.get("name", ""), **result}
                self.log.append("tool/result", payload)
                tool_results.append(payload)

        self.log.append("run/end", {"model_id": active_model,
                                    "iterations": iterations,
                                    "fallback_used": fallback_used,
                                    "stopped_reason": "budget"})
        return {"content": content, "iterations": iterations,
                "tool_results": tool_results, "model_id": active_model,
                "fallback_used": fallback_used, "stopped_reason": "budget"}

    def _memory_review165(self, user_message: str, answer: str) -> None:
        """Review pass ekstraksi fakta (ronde165), sesudah jawaban final.

        Gagal ekstraksi tidak pernah menggagalkan jawaban user: error
        dicatat ke session log, bukan dilempar. Tanpa extractor/store,
        tidak ada apa-apa yang jalan (perilaku ronde164 persis).
        """
        if self.memory_store is None or self.extractor_llm is None:
            return
        if self.chat_privacy == "secret":
            return  # isi chat secret tidak diekstrak ke store umum
        try:
            transcript = f"user: {user_message}\nassistant: {answer}"
            prompt = extraction_prompt(
                transcript, self.memory_store.load())
            raw = self.extractor_llm(
                [{"role": "user", "content": prompt}], [])
            text = raw.get("content", "") if isinstance(raw, dict) else str(raw)
            incoming = parse_extraction(
                text, source_chat=self.chat_id,
                privacy_floor=self.chat_privacy)
            stats = self.memory_store.ingest(incoming) if incoming else {}
            self.log.append("memory/review165",
                            {"extracted": len(incoming), **stats})
        except Exception as exc:  # review tidak boleh merusak run
            self.log.append("memory/review165-error",
                            {"error": f"{type(exc).__name__}: {exc}"})

    def _build_messages(self) -> list[dict]:
        derived = self.log.derive_messages()
        # Invarian dsh: yang dilihat model harus ada di log.
        self.log.assert_reconstructable(derived)
        system = self.system_prompt
        if self.memory_store is not None:
            block = self.memory_store.curated_block(
                chat_privacy=self.chat_privacy)
            if block:
                system = (system + "\n\n" + block) if system else block
        messages = ([{"role": "system", "content": system}]
                    if system else []) + derived
        if self.max_context_tokens:
            messages = compact_messages(messages, self.max_context_tokens)
        return messages
