"""MockLLM scripted untuk test/replay deterministik (pola dsh llm-mock).

Tidak ada jaringan, tidak ada model asli: respons diambil dari antrian,
setiap panggilan dicatat untuk diperiksa test.
"""
from __future__ import annotations

import copy
from typing import Iterable, Optional, Union


class MockLLM:
    """Callable ``llm(messages, tools) -> {content, tool_calls}``.

    Item antrian boleh dict respons, atau Exception untuk mensimulasikan
    kegagalan provider (mis. ProviderError untuk jalur fallback).
    Antrian habis -> respons teks kosong tanpa tool call.
    """

    def __init__(self, responses: Iterable[Union[dict, Exception]] = ()):
        self._queue = list(responses)
        self.calls: list[dict] = []

    def __call__(self, messages: list, tools: Optional[list] = None) -> dict:
        self.calls.append({
            "messages": copy.deepcopy(messages),
            "tools": copy.deepcopy(tools or []),
        })
        if not self._queue:
            return {"content": "", "tool_calls": []}
        item = self._queue.pop(0)
        if isinstance(item, Exception):
            raise item
        return {
            "content": item.get("content", ""),
            "tool_calls": list(item.get("tool_calls") or []),
        }

    @staticmethod
    def tool_call(name: str, args: Optional[dict] = None,
                  content: str = "") -> dict:
        return {"content": content,
                "tool_calls": [{"name": name, "args": args or {}}]}

    @staticmethod
    def text(content: str) -> dict:
        return {"content": content, "tool_calls": []}
