"""Ronde171: identitas diri kanonis, tanpa searching web."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime.self_identity171 import (
    CANONICAL_BLOCK, is_pure_identity_question,
    is_self_identity_question, should_block_external_lookup,
)


class TestRonde171(unittest.TestCase):
    def test_pertanyaan_identitas_terdeteksi(self):
        for text in [
            "siapa bays.ai", "siapa kamu?", "bays.ai itu apa",
            "kamu model apa", "siapa pembuatmu",
            "siapa pemilik kamu", "kemampuanmu apa",
            "kamu bisa apa saja", "who are you",
            "what model are you", "cari tahu siapa kamu",
        ]:
            self.assertTrue(
                is_self_identity_question(text), text)
            self.assertTrue(
                is_pure_identity_question(text), text)

    def test_bukan_identitas(self):
        for text in [
            "siapa presiden Indonesia", "apa itu AI",
            "buka github.com", "cari harga HP hari ini",
            "login github dengan browser", "halo apa kabar",
        ]:
            self.assertFalse(
                is_self_identity_question(text), text)

    def test_pesan_campuran_bukan_murni(self):
        text = "siapa kamu, sekalian login github"
        self.assertTrue(is_self_identity_question(text))
        self.assertFalse(is_pure_identity_question(text))

    def test_gate_pencarian_web_identitas(self):
        # Pertanyaan murni: web_search/web_fetch dicegah.
        self.assertTrue(should_block_external_lookup(
            "siapa bays.ai", "web_search",
            '{"query": "bays.ai"}'))
        self.assertTrue(should_block_external_lookup(
            "kamu model apa", "web_fetch",
            '{"url": "https://example.com"}'))
        # Tool non-web tidak dicegah (app_control boleh).
        self.assertFalse(should_block_external_lookup(
            "kamu model apa", "app_control",
            '{"action": "get_state"}'))
        # Topik lain tetap boleh dicari.
        self.assertFalse(should_block_external_lookup(
            "cari harga HP hari ini", "web_search",
            '{"query": "harga HP"}'))
        # Campuran: query identitas dicegah, query lain lolos.
        mixed = "siapa kamu, sekalian cari harga HP"
        self.assertTrue(should_block_external_lookup(
            mixed, "web_search", '{"query": "siapa bays"}'))
        self.assertFalse(should_block_external_lookup(
            mixed, "web_search", '{"query": "harga HP"}'))

    def test_blok_kanonis_jujur(self):
        for needle in [
            "Bayu Setyawan (BAYYBAYS)", "BUKAN Muse",
            "BUKAN OpenAI", "BUKAN DeepSeek",
            "belum bisa chat offline",
            "video generation belum ada provider",
            "DILARANG web_search",
            "website bernama bays",
            "jangan mengarang nama model",
        ]:
            self.assertIn(needle, CANONICAL_BLOCK)
        # Ramping: blok selalu dibawa tiap run.
        self.assertLess(len(CANONICAL_BLOCK), 2400)


if __name__ == "__main__":
    unittest.main()
