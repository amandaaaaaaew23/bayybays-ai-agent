"""Unit test bays_runtime — stdlib unittest, tanpa jaringan/model asli.

Jalankan dari folder pc-daemon:
    python3 -m unittest discover -s tests -v
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from bays_runtime import (  # noqa: E402
    AgentLoop, MockLLM, ProviderError, SessionLog, ToolPipeline,
    ToolRegistry, build_system_prompt, compact_messages, load_skill,
    load_skill_index, register_builtin_tools,
)


def make_pipeline(workspace, **kwargs):
    registry = register_builtin_tools(ToolRegistry(), workspace)
    return ToolPipeline(registry, **kwargs)


class SessionLogTest(unittest.TestCase):
    def test_derive_messages_skips_non_message_events(self):
        log = SessionLog()
        log.append("run/start", {"model_id": "m1"})
        log.append("user/message", {"content": "halo"})
        log.append("assistant/message", {"content": "", "tool_calls": [
            {"name": "calculator", "args": {"expression": "1+1"}}]})
        log.append("tool/result", {"name": "calculator", "ok": True,
                                   "output": 2, "error_code": None})
        log.append("assistant/message", {"content": "hasilnya 2"})
        messages = log.derive_messages()
        self.assertEqual([m["role"] for m in messages],
                         ["user", "assistant", "tool", "assistant"])
        self.assertEqual(json.loads(messages[2]["content"])["output"], 2)

    def test_resume_continues_seq_and_history(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session.jsonl"
            log = SessionLog(path)
            log.append("user/message", {"content": "pertama"})
            resumed = SessionLog.resume(path)
            event = resumed.append("assistant/message", {"content": "kedua"})
            self.assertEqual(event["seq"], 2)
            self.assertEqual(len(resumed.derive_messages()), 2)

    def test_fork_is_independent(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = SessionLog(Path(tmp) / "a.jsonl")
            log.append("user/message", {"content": "awal"})
            forked = log.fork(Path(tmp) / "b.jsonl")
            forked.append("user/message", {"content": "cabang"})
            self.assertEqual(len(log.derive_messages()), 1)
            self.assertEqual(len(forked.derive_messages()), 2)

    def test_assert_reconstructable_rejects_unlogged_message(self):
        log = SessionLog()
        log.append("user/message", {"content": "tercatat"})
        log.assert_reconstructable([{"role": "user", "content": "tercatat"}])
        with self.assertRaises(AssertionError):
            log.assert_reconstructable([{"role": "user", "content": "selundupan"}])


class ToolPipelineTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.workspace = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_guard_monotonic_deny_cannot_be_overridden(self):
        pipeline = make_pipeline(
            self.workspace,
            guards=[lambda n, a, c: "dilarang kebijakan",
                    lambda n, a, c: True],  # guard ini tidak bisa mengizinkan
        )
        result = pipeline.execute("calculator", {"expression": "1+1"})
        self.assertFalse(result["ok"])
        self.assertEqual(result["error_code"], "GUARD_DENIED")

    def test_guard_allow_passes(self):
        pipeline = make_pipeline(self.workspace,
                                 guards=[lambda n, a, c: True])
        result = pipeline.execute("calculator", {"expression": "2*3"})
        self.assertTrue(result["ok"])
        self.assertEqual(result["output"], 6)

    def test_mutating_without_approval_callback_fails_closed(self):
        pipeline = make_pipeline(self.workspace)
        result = pipeline.execute("file_write",
                                  {"path": "x.txt", "content": "isi"})
        self.assertFalse(result["ok"])
        self.assertEqual(result["error_code"], "APPROVAL_REQUIRED")
        self.assertFalse((self.workspace / "x.txt").exists())

    def test_mutating_approval_denied(self):
        pipeline = make_pipeline(self.workspace,
                                 approval_callback=lambda n, a, c: False)
        result = pipeline.execute("file_write",
                                  {"path": "x.txt", "content": "isi"})
        self.assertEqual(result["error_code"], "APPROVAL_DENIED")

    def test_mutating_approval_granted_writes_file(self):
        pipeline = make_pipeline(self.workspace,
                                 approval_callback=lambda n, a, c: True)
        result = pipeline.execute("file_write",
                                  {"path": "sub/x.txt", "content": "isi"})
        self.assertTrue(result["ok"])
        self.assertEqual((self.workspace / "sub/x.txt").read_text(), "isi")

    def test_path_traversal_rejected(self):
        pipeline = make_pipeline(self.workspace,
                                 approval_callback=lambda n, a, c: True)
        for path in ("../keluar.txt", "a/../../keluar.txt", "/etc/passwd"):
            result = pipeline.execute("file_read", {"path": path})
            self.assertFalse(result["ok"], path)
        result = pipeline.execute("file_write",
                                  {"path": "../keluar.txt", "content": "x"})
        self.assertFalse(result["ok"])
        self.assertFalse((self.workspace.parent / "keluar.txt").exists())

    def test_calculator_rejects_code_execution(self):
        pipeline = make_pipeline(self.workspace)
        for expr in ("__import__('os').system('id')", "open('/etc/passwd')",
                     "x + 1", "[1,2][0]"):
            result = pipeline.execute("calculator", {"expression": expr})
            self.assertFalse(result["ok"], expr)

    def test_calculator_arithmetic_and_functions(self):
        pipeline = make_pipeline(self.workspace)
        result = pipeline.execute("calculator",
                                  {"expression": "sqrt(16) + 2*(3+4)"})
        self.assertEqual(result["output"], 18)

    def test_unknown_tool_structured_error(self):
        pipeline = make_pipeline(self.workspace)
        result = pipeline.execute("tidak_ada", {})
        self.assertEqual(result["error_code"], "UNKNOWN_TOOL")

    def test_tool_timeout(self):
        registry = ToolRegistry()

        @registry.tool("lambat", "tidur lama")
        def lambat():
            import time
            time.sleep(2)
            return "selesai"

        pipeline = ToolPipeline(registry, timeout_seconds=0.1)
        result = pipeline.execute("lambat", {})
        self.assertEqual(result["error_code"], "TOOL_TIMEOUT")

    def test_toolsets_filter_specs(self):
        registry = register_builtin_tools(ToolRegistry(), self.workspace)
        core = registry.names("core")
        coding = registry.names("coding")
        self.assertIn("calculator", core)
        self.assertNotIn("file_write", core)
        self.assertIn("file_write", coding)

    def test_memory_write_then_search(self):
        pipeline = make_pipeline(self.workspace,
                                 approval_callback=lambda n, a, c: True)
        pipeline.execute("memory_write",
                         {"file": "MEMORY.md", "text": "Bayu suka tektok gunung"})
        result = pipeline.execute("memory_search", {"query": "tektok"})
        self.assertTrue(result["ok"])
        self.assertEqual(len(result["output"]), 1)


class AgentLoopTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.workspace = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def make_loop(self, llm, **kwargs):
        pipeline = make_pipeline(self.workspace,
                                 approval_callback=lambda n, a, c: True)
        return AgentLoop(llm, pipeline, SessionLog(),
                         model_id="model-utama", **kwargs)

    def test_loop_two_step_tool_call(self):
        llm = MockLLM([
            MockLLM.tool_call("calculator", {"expression": "6*7"}),
            MockLLM.text("Hasilnya 42."),
        ])
        loop = self.make_loop(llm)
        result = loop.run("berapa 6*7?")
        self.assertEqual(result["content"], "Hasilnya 42.")
        self.assertEqual(result["iterations"], 2)
        self.assertEqual(result["tool_results"][0]["output"], 42)
        # Panggilan kedua harus melihat hasil tool di riwayat.
        roles = [m["role"] for m in llm.calls[1]["messages"]]
        self.assertIn("tool", roles)

    def test_loop_no_tool_call_finishes_immediately(self):
        loop = self.make_loop(MockLLM([MockLLM.text("halo juga")]))
        result = loop.run("halo")
        self.assertEqual(result["iterations"], 1)
        self.assertEqual(result["stopped_reason"], "done")

    def test_loop_budget_exhausted(self):
        llm = MockLLM([MockLLM.tool_call("calculator", {"expression": "1+1"})] * 10)
        loop = self.make_loop(llm, max_iterations=3)
        result = loop.run("hitung terus")
        self.assertEqual(result["iterations"], 3)
        self.assertEqual(result["stopped_reason"], "budget")

    def test_fallback_recorded_in_session_log(self):
        primary = MockLLM([ProviderError("rate limit")])
        fallback = MockLLM([MockLLM.text("dari fallback")])
        loop = self.make_loop(primary, fallback_llm=fallback,
                              fallback_model_id="model-cadangan")
        result = loop.run("halo")
        self.assertTrue(result["fallback_used"])
        self.assertEqual(result["model_id"], "model-cadangan")
        events = [e["type"] for e in loop.log.events()]
        self.assertIn("provider/fallback", events)
        fb = next(e for e in loop.log.events() if e["type"] == "provider/fallback")
        self.assertEqual(fb["payload"]["from_model"], "model-utama")

    def test_provider_error_without_fallback_raises(self):
        loop = self.make_loop(MockLLM([ProviderError("down")]))
        with self.assertRaises(ProviderError):
            loop.run("halo")

    def test_model_pinned_and_logged_per_run(self):
        loop = self.make_loop(MockLLM([MockLLM.text("ok")]))
        loop.run("halo")
        start = next(e for e in loop.log.events() if e["type"] == "run/start")
        self.assertEqual(start["payload"]["model_id"], "model-utama")


class CompactionAndSkillsTest(unittest.TestCase):
    def test_compaction_preserves_head_and_tail(self):
        messages = [{"role": "system", "content": "persona tetap"}]
        for i in range(20):
            messages.append({"role": "user", "content": f"pesan lama {i} " + "x" * 200})
        messages.append({"role": "user", "content": "pesan terakhir penting"})
        compacted = compact_messages(messages, max_tokens=300)
        self.assertEqual(compacted[0]["content"], "persona tetap")
        self.assertEqual(compacted[-1]["content"], "pesan terakhir penting")
        self.assertIn("diringkas", compacted[1]["content"])
        self.assertLess(len(compacted), len(messages))

    def test_compaction_noop_when_small(self):
        messages = [{"role": "user", "content": "kecil"}]
        self.assertEqual(compact_messages(messages, max_tokens=1000), messages)

    def test_skill_index_and_load_on_demand(self):
        with tempfile.TemporaryDirectory() as tmp:
            skill_dir = Path(tmp) / "riset-web"
            skill_dir.mkdir()
            (skill_dir / "SKILL.md").write_text(
                "---\nname: riset-web\ndescription: Riset web terverifikasi\n---\n"
                "# Riset Web\nLangkah detail yang panjang di sini.\n",
                encoding="utf-8")
            index = load_skill_index(tmp)
            self.assertEqual(index[0]["name"], "riset-web")
            self.assertEqual(index[0]["description"], "Riset web terverifikasi")
            full = load_skill(tmp, "riset-web")
            self.assertIn("Langkah detail", full)

    def test_load_skill_rejects_traversal(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                load_skill(tmp, "../rahasia")


class PromptTest(unittest.TestCase):
    def test_prompt_budget_enforced_with_marker(self):
        prompt = build_system_prompt(
            "Kamu adalah bays.",
            user_md="fakta user " * 500,
            memory_md="fakta memori " * 500,
            budget_chars=1500,
        )
        self.assertLessEqual(len(prompt), 1500)
        self.assertIn("[terpotong]", prompt)
        self.assertIn("Kamu adalah bays.", prompt)

    def test_prompt_includes_skill_index_not_body(self):
        prompt = build_system_prompt(
            "Kamu adalah bays.",
            skill_index=[{"name": "riset-web",
                          "description": "Riset web terverifikasi"}],
        )
        self.assertIn("riset-web: Riset web terverifikasi", prompt)

    def test_prompt_small_inputs_unchanged(self):
        prompt = build_system_prompt("Persona.", user_md="Bayu, Jogja.",
                                     memory_md="Suka tektok.")
        self.assertIn("Bayu, Jogja.", prompt)
        self.assertIn("Suka tektok.", prompt)
        self.assertNotIn("[terpotong]", prompt)


if __name__ == "__main__":
    unittest.main()
