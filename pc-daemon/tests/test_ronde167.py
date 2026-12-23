"""Regresi ronde167: trace, output guard, ranking, breaker.

Benchmark ronde166: G1 ZEBRA-156 lama mengalahkan ORCHID166 baru,
H2 JSON valid dibuang jadi kosong, integrasi tanpa trace.
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime import Claim, render_curated_block, search_claims
from bays_runtime.trace167 import (
    ToolFailureBreaker, TraceRecorder, is_valid_json_object,
    output_verdict, wants_json_only,
)

NOW = 1_800_000_000.0
DAY = 86400.0


class TestTrace167(unittest.TestCase):
    def test_summary_tersanitasi_dan_cap(self):
        tr = TraceRecorder(cap=8)
        tr.record("native-core", note="accept")
        tr.record("muse-coordination", status="unavailable",
                  note="no-decomposition-path")
        tr.record("hermes-mobile", tool_name="web_search;rm -rf",
                  duration_ms=120)
        for _ in range(20):
            tr.record("tool", tool_name="calculator")
        tr.record("native-core", note="validate-final")
        self.assertLessEqual(tr.count, 8)
        s = tr.summary()
        self.assertIn("native-core/ok", s)
        self.assertIn("validate-final", s)
        self.assertNotIn("rm -rf", s)
        self.assertNotIn(";", s.split("web_search")[1].split(")")[0]
                         .replace("; ", ""))

    def test_komponen_tidak_dikenal_ditolak(self):
        with self.assertRaises(AssertionError):
            TraceRecorder().record("engine-palsu")


class TestOutputGuard167(unittest.TestCase):
    def test_json_valid_diminta_user_diterima(self):
        prompt = "Jawab hanya dengan JSON valid tanpa teks lain"
        self.assertTrue(wants_json_only(prompt))
        self.assertEqual(
            output_verdict(prompt, '{"kota": "Paris", "angka": 42}'),
            "accept")
        self.assertTrue(is_valid_json_object(
            '```json\n{"kota": "Paris"}\n```'))

    def test_json_tidak_valid_retry_sekali(self):
        prompt = "format json saja"
        self.assertEqual(output_verdict(prompt, "Paris, 42"),
                         "retry-json")
        self.assertEqual(
            output_verdict(prompt, "Paris, 42", json_retry_used=True),
            "accept")

    def test_kosong_dan_normal(self):
        self.assertEqual(output_verdict("halo", "  "), "empty-final")
        self.assertEqual(output_verdict("halo", "hai"), "accept")
        self.assertFalse(wants_json_only("apa itu JSON?"))


class TestRanking167(unittest.TestCase):
    def _claims(self):
        zebra = Claim(
            text="Nama proyek pengujian ZEBRA-156 warna ungu",
            category="proyek", privacy="personal",
            timestamp=NOW - 10 * DAY)
        orchid = Claim(
            text="Nama proyek pengujian ORCHID166 warna hijau zamrud",
            category="proyek", privacy="personal", timestamp=NOW)
        return [zebra, orchid]

    def test_proyek_terbaru_menang_pertanyaan_terbuka(self):
        hits = search_claims(
            self._claims(), "nama proyek pengujian saya apa",
            chat_privacy="public", sending_to_free_gateway=False,
            now=NOW)
        self.assertTrue(hits)
        self.assertIn("ORCHID166", hits[0][0].text)

    def test_curated_terbaru_dulu(self):
        block = render_curated_block(
            self._claims(), chat_privacy="public",
            sending_to_free_gateway=False,
            query="proyek pengujian")
        self.assertLess(block.index("ORCHID166"),
                        block.index("ZEBRA-156"))

    def test_secret_tetap_terisolasi(self):
        secret = Claim(text="proyek pengujian rahasia ORCHID166",
                       category="proyek", privacy="secret",
                       timestamp=NOW)
        hits = search_claims(
            [secret], "proyek pengujian", chat_privacy="public",
            sending_to_free_gateway=False, now=NOW)
        self.assertEqual(hits, [])


class TestBreaker167(unittest.TestCase):
    def test_trip_dan_reset(self):
        b = ToolFailureBreaker(threshold=3)
        for _ in range(3):
            b.record("web_fetch", True)
        self.assertTrue(b.is_tripped("web_fetch"))
        self.assertFalse(b.is_tripped("calculator"))
        b.record("web_fetch", False)
        self.assertFalse(b.is_tripped("web_fetch"))


if __name__ == "__main__":
    unittest.main()
