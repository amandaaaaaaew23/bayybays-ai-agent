"""Ronde168: koordinasi nyata, website builder, AI lokal."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime.coordination168 import (
    extractive_summary, is_safe_project_file, keywords,
    lexical_cosine, slugify, wave_is_parallel_safe, waves,
)


class TestCoordination168(unittest.TestCase):
    def test_gelombang_dependensi(self):
        subs = [
            {"id": "s1", "depends_on": []},
            {"id": "s2", "depends_on": []},
            {"id": "s3", "depends_on": ["s1", "s2"]},
        ]
        result = waves(subs)
        self.assertEqual([[s["id"] for s in w] for w in result],
                         [["s1", "s2"], ["s3"]])

    def test_siklus_ditolak(self):
        subs = [{"id": "a", "depends_on": ["b"]},
                {"id": "b", "depends_on": ["a"]}]
        self.assertIsNone(waves(subs))

    def test_paralel_hanya_read_only(self):
        aman = [{"id": "a", "tool": "calculator"},
                {"id": "b", "tool": "web_search"}]
        tidak = [{"id": "a", "tool": "calculator"},
                 {"id": "b", "tool": "file_write"}]
        subagent = [{"id": "a", "tool": ""},
                    {"id": "b", "tool": ""}]
        self.assertTrue(wave_is_parallel_safe(aman))
        self.assertFalse(wave_is_parallel_safe(tidak))
        self.assertFalse(wave_is_parallel_safe(subagent))


class TestWebsite168(unittest.TestCase):
    def test_slug(self):
        self.assertEqual(slugify("Portofolio Bayu! 2026"),
                         "portofolio-bayu-2026")
        self.assertEqual(slugify("!!!"), "website")

    def test_path_aman(self):
        self.assertTrue(is_safe_project_file("index.html"))
        self.assertTrue(is_safe_project_file("assets/app.js"))
        self.assertFalse(is_safe_project_file("../secret.html"))
        self.assertFalse(is_safe_project_file("/etc/passwd.html"))
        self.assertFalse(is_safe_project_file("run.sh"))
        self.assertFalse(is_safe_project_file(".hidden.html"))
        self.assertFalse(is_safe_project_file("a/b/c/d.html"))


class TestLocalAI168(unittest.TestCase):
    TEXT = ("Kucing oranye tidur di teras rumah setiap pagi. "
            "Anjing tetangga menggonggong keras sekali. "
            "Kucing oranye itu suka tidur di bawah matahari pagi. "
            "Burung kecil hinggap di pagar sebentar.")

    def test_ringkasan_memilih_kalimat_inti(self):
        summary = extractive_summary(self.TEXT, max_sentences=2)
        self.assertIn("Kucing oranye", summary)
        self.assertLessEqual(summary.count("."), 2)

    def test_keyword_dan_kosinus(self):
        self.assertIn("kucing", keywords(self.TEXT))
        self.assertGreater(
            lexical_cosine("kucing tidur di teras",
                           "kucing tidur di rumah"), 0.3)
        self.assertEqual(
            lexical_cosine("kucing tidur", "pesawat terbang"), 0.0)


if __name__ == "__main__":
    unittest.main()
