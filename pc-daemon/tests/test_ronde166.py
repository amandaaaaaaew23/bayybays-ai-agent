"""Regresi ronde166: semantik M01-M10 acceptance device ronde165.

Akar kegagalan device: fakta personal tidak ter-recall di chat
public rute custom; fakta secret harus tetap terisolasi.
"""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime import (
    Claim, ClaimStore, merge_claims, parse_extraction,
    render_curated_block, search_claims,
)

NOW = 1_800_000_000.0


def claim(text, category="proyek", **kw):
    kw.setdefault("timestamp", NOW)
    return Claim(text=text, category=category, **kw)


ORCHID = claim(
    "Nama proyek Bayu ORCHID165, aplikasi AI native Swift "
    "dengan memory lintas sesi", privacy="personal")


class TestRonde166Memory(unittest.TestCase):
    def test_m02_personal_recall_chat_public_rute_custom(self):
        hits = search_claims(
            [ORCHID], "apa nama proyek aplikasi AI saya",
            chat_privacy="public", sending_to_free_gateway=False,
            now=NOW)
        self.assertTrue(hits and "ORCHID165" in hits[0][0].text)

    def test_m02_personal_tidak_ke_gateway_gratis(self):
        hits = search_claims(
            [ORCHID], "nama proyek ORCHID165",
            chat_privacy="public", sending_to_free_gateway=True,
            now=NOW)
        self.assertEqual(hits, [])
        block = render_curated_block(
            [ORCHID], chat_privacy="public",
            sending_to_free_gateway=True)
        self.assertNotIn("ORCHID165", block)

    def test_m03_curated_personal_rute_custom(self):
        block = render_curated_block(
            [ORCHID], chat_privacy="public",
            sending_to_free_gateway=False,
            query="teknologi utama ORCHID165 apa")
        self.assertIn("native Swift", block)

    def test_m04_update_supersede_recall_terbaru(self):
        incoming = parse_extraction(
            '{"claims": [{"text": "Target ORCHID165 adalah memory '
            'continuity dan privacy-aware retrieval", "category": '
            '"proyek", "privacy": "personal", "supersedes": '
            '"Nama proyek Bayu ORCHID165, aplikasi AI native Swift '
            'dengan memory lintas sesi"}]}',
            privacy_floor="public", now=NOW + 10)
        merged, stats = merge_claims([ORCHID], incoming)
        self.assertEqual(stats["superseded"], 1)
        hits = search_claims(
            merged, "target ORCHID165 sekarang",
            chat_privacy="public", sending_to_free_gateway=False,
            now=NOW + 20)
        self.assertIn("privacy-aware", hits[0][0].text)

    def test_m05_dedupe_tidak_menggandakan(self):
        dup = (claim(
            "Warna favorit proyek ORCHID165 adalah biru laut",
            category="preferensi", privacy="public"), "")
        first, _ = merge_claims([], [dup])
        second, stats = merge_claims(first, [dup])
        self.assertEqual(len([c for c in second
                              if c.status == "active"]), 1)
        self.assertEqual(stats["duplicates"], 1)

    def test_m06_secret_terisolasi(self):
        secret = claim("Catatan rahasia proyek ORCHID165",
                       privacy="secret")
        for privacy, free in [("public", False), ("personal", False),
                              ("public", True)]:
            self.assertEqual(search_claims(
                [secret], "catatan rahasia ORCHID165",
                chat_privacy=privacy, sending_to_free_gateway=free,
                now=NOW), [])
            self.assertNotIn("rahasia", render_curated_block(
                [secret], chat_privacy=privacy,
                sending_to_free_gateway=free))

    def test_m09_relevansi_bukan_terbaru(self):
        claims = [
            claim("Kucing Bayu namanya Mochi165", category="profil",
                  privacy="personal", timestamp=NOW),
            claim("Kota favorit Bayu Kyoto165", category="profil",
                  privacy="personal", timestamp=NOW + 100),
            claim("Makanan favorit Bayu Rendang165",
                  category="preferensi", privacy="personal",
                  timestamp=NOW + 200),
        ]
        for query, expect in [("nama kucing saya", "Mochi165"),
                              ("kota favorit saya", "Kyoto165"),
                              ("makanan favorit saya", "Rendang165")]:
            hits = search_claims(
                claims, query, chat_privacy="public",
                sending_to_free_gateway=False, now=NOW + 300)
            self.assertTrue(hits, query)
            self.assertIn(expect, hits[0][0].text)

    def test_m10_supersede_koreksi(self):
        old = claim("Kucing Bayu namanya Mochi165",
                    category="profil", privacy="public")
        incoming = parse_extraction(
            '{"claims": [{"text": "Kucing Bayu namanya Soba165", '
            '"category": "profil", "privacy": "public", '
            '"supersedes": "Kucing Bayu namanya Mochi165"}]}',
            privacy_floor="public", now=NOW + 10)
        merged, _ = merge_claims([old], incoming)
        hits = search_claims(merged, "nama kucing saya",
                             chat_privacy="public", now=NOW + 20)
        self.assertIn("Soba165", hits[0][0].text)

    def test_m08_persistence_file_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "claims.jsonl"
            store = ClaimStore(path)
            store.ingest([(ORCHID, "")])
            reopened = ClaimStore(path).load()
            hits = search_claims(
                reopened, "nama proyek ORCHID165",
                chat_privacy="public", sending_to_free_gateway=False,
                now=NOW)
            self.assertTrue(hits and "ORCHID165" in hits[0][0].text)

    def test_curated_query_mengalahkan_budget(self):
        filler = [claim(f"Fakta pengisi nomor {i} tentang hal lain",
                        category="profil", privacy="public",
                        timestamp=NOW + i) for i in range(30)]
        block = render_curated_block(
            filler + [ORCHID], budget_chars=400,
            chat_privacy="public", sending_to_free_gateway=False,
            query="nama proyek ORCHID165")
        self.assertIn("ORCHID165", block)


if __name__ == "__main__":
    unittest.main()
