"""Tool registry + pipeline terjaga (pola Hermes toolset + dsh pipeline).

Pipeline: pre-hook -> guard monotonik -> approval (tool mutating)
-> execute (timeout) -> post-hook -> hasil terstruktur.

Guard bersifat monotonik: guard hanya bisa menolak. Bila satu guard
menolak, guard lain tidak bisa membatalkannya — tidak ada jalur
"izinkan" yang menimpa penolakan.
"""
from __future__ import annotations

import ast
import math
import operator
from concurrent.futures import ThreadPoolExecutor, TimeoutError as FutureTimeout
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterable, Optional, Union

TOOLSETS = ("core", "research", "browser", "coding")


@dataclass
class Tool:
    name: str
    description: str
    func: Callable[..., Any]
    mutating: bool = False
    toolsets: frozenset = frozenset({"core"})
    parameters: dict = field(default_factory=lambda: {"type": "object", "properties": {}})

    def spec(self) -> dict:
        return {
            "name": self.name,
            "description": self.description,
            "parameters": self.parameters,
            "mutating": self.mutating,
        }


class ToolRegistry:
    """Registry self-register: tool mendaftarkan dirinya via decorator."""

    def __init__(self):
        self._tools: dict[str, Tool] = {}

    def tool(
        self,
        name: str,
        description: str = "",
        *,
        mutating: bool = False,
        toolsets: Iterable[str] = ("core",),
        parameters: Optional[dict] = None,
    ):
        def decorator(func):
            self.register(
                Tool(
                    name=name,
                    description=description or (func.__doc__ or "").strip(),
                    func=func,
                    mutating=mutating,
                    toolsets=frozenset(toolsets),
                    parameters=parameters or {"type": "object", "properties": {}},
                )
            )
            return func

        return decorator

    def register(self, tool: Tool) -> Tool:
        self._tools[tool.name] = tool
        return tool

    def get(self, name: str) -> Optional[Tool]:
        return self._tools.get(name)

    def names(self, toolset: Optional[str] = None) -> list[str]:
        if toolset is None:
            return sorted(self._tools)
        return sorted(
            name for name, t in self._tools.items() if toolset in t.toolsets
        )

    def specs(self, toolset: Optional[str] = None) -> list[dict]:
        """Skema tool yang ditawarkan ke model untuk satu toolset."""
        return [self._tools[name].spec() for name in self.names(toolset)]


def _result(ok: bool, output: Any = None, error_code: Optional[str] = None,
            error: Optional[str] = None) -> dict:
    return {"ok": ok, "output": output, "error_code": error_code, "error": error}


class ToolPipeline:
    """Satu pintu eksekusi tool. Tidak ada jalur eksekusi di luar sini.

    - pre_hooks: ``fn(name, args, context) -> args | None`` (boleh
      mengubah argumen sebelum guard menilai).
    - guards: ``fn(name, args, context) -> True/None | False | str``.
      False/str = tolak (str adalah alasannya). Semua guard dijalankan;
      satu penolakan cukup dan tidak bisa dibatalkan guard lain.
    - approval_callback: ``fn(name, args, context) -> bool``, wajib
      untuk tool mutating. Tanpa callback, tool mutating ditolak
      (fail-closed).
    - post_hooks: ``fn(name, args, result, context) -> result | None``.
    """

    def __init__(
        self,
        registry: ToolRegistry,
        *,
        guards: Iterable[Callable] = (),
        pre_hooks: Iterable[Callable] = (),
        post_hooks: Iterable[Callable] = (),
        approval_callback: Optional[Callable] = None,
        timeout_seconds: float = 30.0,
    ):
        self.registry = registry
        self.guards = list(guards)
        self.pre_hooks = list(pre_hooks)
        self.post_hooks = list(post_hooks)
        self.approval_callback = approval_callback
        self.timeout_seconds = timeout_seconds

    def execute(self, name: str, args: Optional[dict] = None,
                context: Optional[dict] = None) -> dict:
        args = dict(args or {})
        context = context or {}
        tool = self.registry.get(name)
        if tool is None:
            return _result(False, error_code="UNKNOWN_TOOL",
                           error=f"tool tidak dikenal: {name}")

        for hook in self.pre_hooks:
            replaced = hook(name, args, context)
            if isinstance(replaced, dict):
                args = replaced

        denials = []
        for guard in self.guards:
            verdict = guard(name, args, context)
            if verdict is False:
                denials.append("ditolak guard")
            elif isinstance(verdict, str) and verdict:
                denials.append(verdict)
        if denials:
            return _result(False, error_code="GUARD_DENIED",
                           error="; ".join(denials))

        if tool.mutating:
            if self.approval_callback is None:
                return _result(False, error_code="APPROVAL_REQUIRED",
                               error=f"tool mutating {name} butuh approval")
            if not self.approval_callback(name, args, context):
                return _result(False, error_code="APPROVAL_DENIED",
                               error=f"approval ditolak untuk {name}")

        # Timeout via thread: panggilan yang menggantung tidak bisa
        # dibunuh paksa di Python, tapi loop tidak ikut menggantung.
        executor = ThreadPoolExecutor(max_workers=1)
        try:
            future = executor.submit(tool.func, **args)
            output = future.result(timeout=self.timeout_seconds)
            result = _result(True, output=output)
        except FutureTimeout:
            result = _result(False, error_code="TOOL_TIMEOUT",
                             error=f"{name} melebihi {self.timeout_seconds} dtk")
        except Exception as exc:  # error tool adalah data untuk model
            result = _result(False, error_code="TOOL_ERROR",
                             error=f"{type(exc).__name__}: {exc}")
        finally:
            executor.shutdown(wait=False)

        for hook in self.post_hooks:
            replaced = hook(name, args, result, context)
            if isinstance(replaced, dict):
                result = replaced
        return result


# ----------------------------------------------------------------------
# Tool bawaan yang aman
# ----------------------------------------------------------------------

_BIN_OPS = {
    ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
    ast.Div: operator.truediv, ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod, ast.Pow: operator.pow,
}
_FUNCS = {"sqrt": math.sqrt, "abs": abs, "min": min, "max": max, "round": round}


def _eval_ast(node: ast.AST) -> float:
    if isinstance(node, ast.Expression):
        return _eval_ast(node.body)
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)):
        return node.value
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.UAdd, ast.USub)):
        value = _eval_ast(node.operand)
        return +value if isinstance(node.op, ast.UAdd) else -value
    if isinstance(node, ast.BinOp) and type(node.op) in _BIN_OPS:
        left, right = _eval_ast(node.left), _eval_ast(node.right)
        if isinstance(node.op, ast.Pow) and abs(right) > 1000:
            raise ValueError("eksponen terlalu besar")
        return _BIN_OPS[type(node.op)](left, right)
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) \
            and node.func.id in _FUNCS and not node.keywords:
        return _FUNCS[node.func.id](*[_eval_ast(a) for a in node.args])
    raise ValueError(f"ekspresi tidak diizinkan: {type(node).__name__}")


def safe_calculate(expression: str) -> float:
    """Kalkulator AST terbatas — bukan eval bebas, tanpa nama/atribut."""
    return _eval_ast(ast.parse(expression, mode="eval"))


def _resolve_in_workspace(root: Path, rel_path: str) -> Path:
    candidate = (root / rel_path).resolve()
    if candidate != root and root not in candidate.parents:
        raise ValueError(f"path di luar workspace ditolak: {rel_path}")
    return candidate


def register_builtin_tools(registry: ToolRegistry,
                           workspace_root: Union[str, Path]) -> ToolRegistry:
    """Daftarkan tool bawaan. Semua file dibatasi di workspace_root.

    Toolset ``browser`` sengaja belum punya tool bawaan (belum ada
    browser di runtime ini); plugin/browser tool mendaftarkan dirinya
    ke toolset itu nanti.
    """
    root = Path(workspace_root).resolve()
    root.mkdir(parents=True, exist_ok=True)

    @registry.tool("get_datetime", "Tanggal & waktu saat ini (UTC + lokal).",
                   toolsets=TOOLSETS)
    def get_datetime() -> dict:
        now = datetime.now().astimezone()
        return {"local": now.isoformat(), "utc": datetime.now(timezone.utc).isoformat()}

    @registry.tool(
        "calculator", "Hitung ekspresi aritmetika aman, mis. '2*(3+4)'.",
        toolsets=("core", "research", "coding"),
        parameters={"type": "object",
                    "properties": {"expression": {"type": "string"}},
                    "required": ["expression"]},
    )
    def calculator(expression: str) -> float:
        return safe_calculate(expression)

    @registry.tool(
        "file_read", "Baca file teks di dalam workspace.",
        toolsets=("core", "research", "coding"),
        parameters={"type": "object",
                    "properties": {"path": {"type": "string"}},
                    "required": ["path"]},
    )
    def file_read(path: str) -> str:
        return _resolve_in_workspace(root, path).read_text(encoding="utf-8")

    @registry.tool(
        "file_write", "Tulis file teks di dalam workspace (mutating).",
        mutating=True, toolsets=("coding",),
        parameters={"type": "object",
                    "properties": {"path": {"type": "string"},
                                   "content": {"type": "string"}},
                    "required": ["path", "content"]},
    )
    def file_write(path: str, content: str) -> str:
        target = _resolve_in_workspace(root, path)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")
        return f"tertulis: {path} ({len(content)} char)"

    @registry.tool(
        "memory_search",
        "Cari memori lintas sesi (klaim terkurasi ronde165: stemming + "
        "sinonim + TF-IDF) dan baris MEMORY.md/USER.md workspace.",
        toolsets=("core", "research"),
        parameters={"type": "object",
                    "properties": {"query": {"type": "string"}},
                    "required": ["query"]},
    )
    def memory_search(query: str) -> list[str]:
        # Ronde165: klaim antar sesi dulu (ranking semantik-ringan,
        # ambang relevansi), baris file lama sebagai pelengkap.
        hits = []
        claims_path = root / "memory" / "claims.jsonl"
        if claims_path.is_file():
            from .memory165 import ClaimStore
            for claim, score in ClaimStore(claims_path).search(query):
                hits.append(f"[klaim {claim.category} skor {score}] "
                            f"{claim.text}")
        terms = [t.lower() for t in query.split() if len(t) >= 2]
        for fname in ("MEMORY.md", "USER.md"):
            fpath = root / fname
            if not fpath.exists():
                continue
            for line in fpath.read_text(encoding="utf-8").splitlines():
                if line.strip() and any(t in line.lower() for t in terms):
                    hits.append(f"{fname}: {line.strip()}")
        return hits

    @registry.tool(
        "memory_write", "Tambah satu baris fakta ke MEMORY.md/USER.md (mutating).",
        mutating=True, toolsets=("core", "research"),
        parameters={"type": "object",
                    "properties": {
                        "file": {"type": "string", "enum": ["MEMORY.md", "USER.md"]},
                        "text": {"type": "string"}},
                    "required": ["text"]},
    )
    def memory_write(text: str, file: str = "MEMORY.md") -> str:
        if file not in ("MEMORY.md", "USER.md"):
            raise ValueError("file memori harus MEMORY.md atau USER.md")
        with (root / file).open("a", encoding="utf-8") as fh:
            fh.write(text.rstrip() + "\n")
        return f"tersimpan ke {file}"

    return registry
