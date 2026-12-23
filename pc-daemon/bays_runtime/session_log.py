"""Append-only session event log (pola DeepSeek Harness).

Invarian: *model-visible means logged* — apa pun yang masuk ke request
model harus bisa direkonstruksi dari log. Riwayat pesan tidak disimpan
sebagai state terpisah; ia diturunkan (derive) dari log ini.
"""
from __future__ import annotations

import json
import shutil
import time
from pathlib import Path
from typing import Any, Iterable, Optional, Union

# Tipe event yang menjadi pesan model. Event lain (run/start,
# provider/fallback, audit, ...) adalah fakta sesi, bukan pesan.
_MESSAGE_ROLES = {
    "user/message": "user",
    "assistant/message": "assistant",
    "tool/result": "tool",
}


def format_tool_result(payload: dict) -> str:
    """Bentuk kanonik isi pesan tool — dipakai loop dan derive agar sama."""
    return json.dumps(
        {
            "ok": bool(payload.get("ok")),
            "output": payload.get("output"),
            "error_code": payload.get("error_code"),
        },
        ensure_ascii=False,
        sort_keys=True,
        default=str,
    )


class SessionLog:
    """Log event append-only berbasis JSONL.

    ``path=None`` berarti in-memory (untuk test). File yang sudah ada
    dilanjutkan (resume): nomor urut diteruskan, tidak ditimpa.
    """

    def __init__(self, path: Optional[Union[str, Path]] = None):
        self.path = Path(path) if path is not None else None
        self._memory: list[dict] = []
        self._seq = 0
        if self.path is not None:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            if self.path.exists():
                for event in self._read_file():
                    self._seq = max(self._seq, int(event.get("seq", 0)))

    # -- tulis ---------------------------------------------------------
    def append(self, event_type: str, payload: Optional[dict] = None) -> dict:
        self._seq += 1
        event = {
            "seq": self._seq,
            "ts": time.time(),
            "type": event_type,
            "payload": payload or {},
        }
        if self.path is None:
            self._memory.append(event)
        else:
            with self.path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(event, ensure_ascii=False, default=str) + "\n")
        return event

    # -- baca ----------------------------------------------------------
    def _read_file(self) -> list[dict]:
        events = []
        with self.path.open(encoding="utf-8") as fh:  # type: ignore[union-attr]
            for line in fh:
                line = line.strip()
                if line:
                    events.append(json.loads(line))
        return events

    def events(self) -> list[dict]:
        if self.path is None:
            return list(self._memory)
        return self._read_file() if self.path.exists() else []

    # -- derive --------------------------------------------------------
    def derive_messages(self) -> list[dict]:
        """Turunkan riwayat pesan model dari log. Event non-pesan dilewati."""
        messages: list[dict] = []
        for event in self.events():
            role = _MESSAGE_ROLES.get(event.get("type", ""))
            if role is None:
                continue
            payload = event.get("payload") or {}
            if role == "tool":
                msg: dict[str, Any] = {
                    "role": "tool",
                    "name": payload.get("name", "tool"),
                    "content": format_tool_result(payload),
                }
            else:
                msg = {"role": role, "content": payload.get("content", "")}
                if payload.get("tool_calls"):
                    msg["tool_calls"] = payload["tool_calls"]
            messages.append(msg)
        return messages

    def assert_reconstructable(self, messages: Iterable[dict]) -> None:
        """Pastikan setiap pesan yang dilihat model ada di log.

        Pemeriksaan sederhana: (role, content) tiap pesan harus muncul
        sebagai subsekuens dari pesan hasil derive. Pesan system tidak
        diperiksa di sini — ia dibangun dari standing files, bukan log;
        pemanggil menyaringnya sebelum memanggil fungsi ini.
        """
        derived = [(m["role"], m.get("content", "")) for m in self.derive_messages()]
        pos = 0
        for msg in messages:
            key = (msg.get("role"), msg.get("content", ""))
            while pos < len(derived) and derived[pos] != key:
                pos += 1
            if pos >= len(derived):
                raise AssertionError(
                    f"pesan tidak terrekonstruksi dari session log: {key!r}"
                )
            pos += 1

    # -- fork / resume ---------------------------------------------------
    @classmethod
    def resume(cls, path: Union[str, Path]) -> "SessionLog":
        """Buka kembali log yang ada; append berikutnya meneruskan seq."""
        return cls(path)

    def fork(self, new_path: Union[str, Path]) -> "SessionLog":
        """Salin log ke file baru; kedua cabang lalu berjalan sendiri."""
        new_path = Path(new_path)
        new_path.parent.mkdir(parents=True, exist_ok=True)
        if self.path is not None and self.path.exists():
            shutil.copyfile(self.path, new_path)
        else:
            with new_path.open("w", encoding="utf-8") as fh:
                for event in self._memory:
                    fh.write(json.dumps(event, ensure_ascii=False, default=str) + "\n")
        return SessionLog(new_path)
