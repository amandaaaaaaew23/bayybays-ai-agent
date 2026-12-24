"""Ronde169: checkpoint/resume, history, skill, katalog."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime.agent_runtime169 import (
    CORE_TOOLS, cap_history, catalog_filter, is_complete,
    latest_incomplete, lessons_block, pending_subtasks,
    valid_skill_name,
)

CP = {"id": "cp-1", "goal": "riset", "updated_at": 2,
      "subtasks": [
          {"id": "s1", "status": "done", "depends_on": []},
          {"id": "s2", "status": "failed",
           "depends_on": ["s1"]},
          {"id": "s3", "status": "pending",
           "depends_on": ["s2"]},
      ]}


class TestRonde169(unittest.TestCase):
    def test_resume_hanya_belum_done(self):
        pending = pending_subtasks(CP)
        self.assertEqual([s["id"] for s in pending],
                         ["s2", "s3"])
        # Dependensi s1 yang done dibuang, s2 tetap.
        self.assertEqual(pending[0]["depends_on"], [])
        self.assertEqual(pending[1]["depends_on"], ["s2"])

    def test_complete_dan_latest_incomplete(self):
        done = {"id": "cp-0", "updated_at": 3, "subtasks": [
            {"id": "s1", "status": "done"}]}
        self.assertTrue(is_complete(done))
        self.assertFalse(is_complete(CP))
        self.assertEqual(
            latest_incomplete([CP, done])["id"], "cp-1")
        self.assertIsNone(latest_incomplete([done]))

    def test_history_cap_dan_lessons(self):
        entries = [{"fail_count": 1,
                    "error_summary": "timeout browser"}
                   for _ in range(60)]
        self.assertEqual(len(cap_history(entries)), 50)
        block = lessons_block(entries)
        self.assertIn("60x gagal: timeout browser", block)
        self.assertLessEqual(len(block), 600)
        self.assertEqual(lessons_block(
            [{"fail_count": 0, "error_summary": ""}]), "")

    def test_skill_name(self):
        self.assertEqual(valid_skill_name("Riset-Harian"),
                         "riset-harian")
        self.assertIsNone(valid_skill_name("a"))
        self.assertIsNone(valid_skill_name("nama skill!"))
        self.assertIsNone(valid_skill_name("../etc"))

    def test_catalog_dan_core(self):
        specs = [
            {"name": "web_search", "label": "Cari",
             "description": "cari web"},
            {"name": "calculator", "label": "Hitung",
             "description": "matematika"},
        ]
        self.assertEqual(
            [s["name"] for s in catalog_filter(specs, "web")],
            ["web_search"])
        self.assertEqual(len(catalog_filter(specs)), 2)
        for core in ("agent_checkpoint", "agent_skill",
                     "tool_catalog", "agent_plan"):
            self.assertIn(core, CORE_TOOLS)


if __name__ == "__main__":
    unittest.main()
