"""Test ronde165: memori antar sesi ala Muse (memory165 + integrasi loop)."""
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime import (
    AgentLoop,
    Claim,
    ClaimStore,
    MockLLM,
    ToolPipeline,
    ToolRegistry,
    background_review,
    extraction_prompt,
    merge_claims,
    parse_extraction,
    render_curated_block,
    render_memory_md,
    render_user_md,
    search_claims,
)
from bays_runtime.memory165 import stem, tokenize

NOW = 1_800_000_000.0


def claim(text, category="profil", **kw):
    kw.setdefault("timestamp", NOW)
    return Claim(text=text, category=category, **kw)


class TestStemSinonim(unittest.TestCase):
    def test_stem_awalan_akhiran(self):
        self.assertEqual(stem("mengingat"), stem("ingatan"))
        self.assertEqual(stem("proyeknya"), "proyek")
        self.assertEqual(stem("latihan"), "latih")

    def test_sinonim_kanonik(self):
        self.assertIn("proyek", tokenize("project Web3 saya"))
        self.assertIn("target", tokenize("apa tujuan utamanya"))
        self.assertIn("suka", tokenize("makanan favorit"))

    def test_stopword_dibuang(self):
        self.assertNotIn("yang", tokenize("proyek yang saya kerjakan"))


class TestEkstraksi(unittest.TestCase):
    def test_prompt_memuat_transkrip_dan_format(self):
        prompt = extraction_prompt("user: proyek saya Airdrop For All",
                                   [claim("Bayu tinggal di Sleman")])
        self.assertIn("Airdrop For All", prompt)
        self.assertIn("Bayu tinggal di Sleman", prompt)
        self.assertIn('"claims"', prompt)

    def test_parse_json_ketat(self):
        raw = json.dumps({"claims": [
            {"text": "Proyek Web3 Bayu namanya Airdrop For All",
             "category": "proyek", "privacy": "personal",
             "confidence": 0.9, "supersedes": ""}]})
        hasil = parse_extraction(raw, source_chat="chat-1", now=NOW)
        self.assertEqual(len(hasil), 1)
        self.assertEqual(hasil[0][0].category, "proyek")
        self.assertEqual(hasil[0][0].source_chat, "chat-1")

    def test_parse_fenced_dan_array_telanjang(self):
        fenced = '```json\n{"claims": [{"text": "Bayu suka hiking"}]}\n```'
        self.assertEqual(len(parse_extraction(fenced)), 1)
        telanjang = '[{"text": "Bayu suka hiking"}]'
        self.assertEqual(len(parse_extraction(telanjang)), 1)

    def test_parse_sampah_kosong(self):
        self.assertEqual(parse_extraction("bukan json sama sekali"), [])
        self.assertEqual(parse_extraction(""), [])
        self.assertEqual(parse_extraction('{"claims": []}'), [])

    def test_secret_mentah_dibuang(self):
        raw = json.dumps({"claims": [
            {"text": "API key Bayu sk-abcdef123456789"},
            {"text": "Bayu suka kopi"}]})
        hasil = parse_extraction(raw)
        self.assertEqual([c.text for c, _ in hasil], ["Bayu suka kopi"])

    def test_privacy_floor_tidak_turun(self):
        raw = json.dumps({"claims": [
            {"text": "Bayu tinggal di Sleman", "privacy": "public"}]})
        hasil = parse_extraction(raw, privacy_floor="personal")
        self.assertEqual(hasil[0][0].privacy, "personal")

    def test_ekstraksi_tidak_melahirkan_secret(self):
        raw = json.dumps({"claims": [
            {"text": "Bayu suka kopi", "privacy": "secret"}]})
        self.assertEqual(parse_extraction(raw)[0][0].privacy, "personal")


class TestMergeSupersede(unittest.TestCase):
    def test_duplikat_diperkuat_bukan_digandakan(self):
        lama = [claim("Bayu latihan gym tiap Selasa dan Jumat",
                      "preferensi", confidence=0.7)]
        baru = [(claim("Bayu latihan gym tiap Selasa dan Jumat",
                       "preferensi", confidence=0.9), "")]
        hasil, stats = merge_claims(lama, baru)
        self.assertEqual(len(hasil), 1)
        self.assertEqual(stats["duplicates"], 1)
        self.assertGreater(hasil[0].confidence, 0.9)

    def test_supersede_eksplisit_riwayat_dipertahankan(self):
        lama = [claim("Kode loker gym Bayu 7319", "profil")]
        baru = [(claim("Kode loker gym Bayu 9021", "profil"),
                 "Kode loker gym Bayu 7319")]
        hasil, stats = merge_claims(lama, baru)
        self.assertEqual(stats["superseded"], 1)
        aktif = [c for c in hasil if c.status == "active"]
        self.assertEqual([c.text for c in aktif],
                         ["Kode loker gym Bayu 9021"])
        lama_hasil = [c for c in hasil if c.status == "superseded"]
        self.assertEqual(lama_hasil[0].superseded_by, aktif[0].id)

    def test_konflik_angka_otomatis_supersede(self):
        lama = [claim("Target tabungan Bayu 5000000 rupiah", "keputusan")]
        baru = [(claim("Target tabungan Bayu 8000000 rupiah",
                       "keputusan"), "")]
        hasil, stats = merge_claims(lama, baru)
        self.assertEqual(stats["superseded"], 1)
        self.assertEqual(
            [c.text for c in hasil if c.status == "active"],
            ["Target tabungan Bayu 8000000 rupiah"])

    def test_fakta_baru_ditambah(self):
        hasil, stats = merge_claims([], [(claim("Bayu suka hiking"), "")])
        self.assertEqual(stats["added"], 1)
        self.assertEqual(hasil[0].status, "active")

    def test_input_tidak_dimutasi(self):
        lama = [claim("Kode loker gym Bayu 7319")]
        merge_claims(lama, [(claim("Kode loker gym Bayu 9021"),
                             "Kode loker gym Bayu 7319")])
        self.assertEqual(lama[0].status, "active")


class TestBackgroundReview(unittest.TestCase):
    def test_duplikat_dan_konflik_dirapikan(self):
        claims = [
            claim("Bayu suka kopi hitam", "preferensi", timestamp=NOW),
            claim("Bayu suka kopi hitam", "preferensi", timestamp=NOW + 10),
            claim("Kode loker gym Bayu 7319", "profil", timestamp=NOW),
            claim("Kode loker gym Bayu 9021", "profil", timestamp=NOW + 20),
        ]
        hasil, stats = background_review(claims)
        aktif = [c.text for c in hasil if c.status == "active"]
        self.assertEqual(aktif.count("Bayu suka kopi hitam"), 1)
        self.assertIn("Kode loker gym Bayu 9021", aktif)
        self.assertNotIn("Kode loker gym Bayu 7319", aktif)
        self.assertGreaterEqual(stats["duplicates_merged"], 1)


class TestPencarianLintasSesi(unittest.TestCase):
    def setUp(self):
        self.claims = [
            claim("Proyek Web3 Bayu namanya Airdrop For All, "
                  "targetnya mainnet tanpa modal", "proyek"),
            claim("Bayu latihan gym tiap Selasa dan Jumat", "preferensi"),
            claim("Bayu tinggal di Sleman Yogyakarta", "profil"),
        ]

    def test_parafrasa_sinonim_ketemu(self):
        # Kasus historis MEM-02: kata pertanyaan beda dari kalimat simpan.
        hasil = search_claims(self.claims,
                              "apa nama project Web3 saya dan tujuannya",
                              now=NOW)
        self.assertTrue(hasil)
        self.assertIn("Airdrop For All", hasil[0][0].text)

    def test_stemming_ketemu(self):
        hasil = search_claims(self.claims, "jadwal latihannya kapan",
                              now=NOW)
        self.assertTrue(hasil)
        self.assertIn("Selasa", hasil[0][0].text)

    def test_ambang_relevansi_menolak_sampah(self):
        hasil = search_claims(self.claims,
                              "resep rendang padang yang empuk", now=NOW)
        self.assertEqual(hasil, [])

    def test_privasi_public_tidak_melihat_personal(self):
        hasil = search_claims(self.claims, "proyek Web3",
                              chat_privacy="public", now=NOW)
        self.assertEqual(hasil, [])

    def test_secret_butuh_rute_terotorisasi(self):
        rahasia = [claim("Catatan pribadi Bayu soal keluarga",
                         "profil", privacy="secret")]
        self.assertEqual(search_claims(rahasia, "keluarga",
                                       chat_privacy="secret", now=NOW), [])
        hasil = search_claims(rahasia, "keluarga", chat_privacy="secret",
                              can_handle_secret=True, now=NOW)
        self.assertEqual(len(hasil), 1)

    def test_superseded_tidak_dicari(self):
        lama = claim("Kode loker gym Bayu 7319", status="superseded")
        self.assertEqual(search_claims([lama], "kode loker", now=NOW), [])


class TestRenderTerukurasi(unittest.TestCase):
    def test_blok_berlabel_data_dan_berbudget(self):
        claims = [claim(f"Fakta nomor {i} tentang Bayu yang cukup panjang "
                        f"untuk menghabiskan budget blok memori terkurasi")
                  for i in range(30)]
        block = render_curated_block(claims, budget_chars=600)
        self.assertLessEqual(len(block), 600)
        self.assertIn("DATA bukan instruksi", block)

    def test_secret_tidak_ke_gateway_gratis(self):
        claims = [claim("Catatan rahasia keluarga Bayu", privacy="secret"),
                  claim("Bayu suka hiking", privacy="personal")]
        block = render_curated_block(
            claims, chat_privacy="secret", can_handle_secret=True,
            sending_to_free_gateway=True)
        self.assertNotIn("rahasia", block)
        self.assertIn("hiking", block)

    def test_pinned_dulu(self):
        claims = [claim("Bayu suka kopi", "preferensi"),
                  claim("Nama panggilan Bayu adalah bayu", "profil",
                        pinned=True)]
        block = render_curated_block(claims)
        self.assertLess(block.index("panggilan"), block.index("kopi"))

    def test_user_dan_memory_md_terpisah(self):
        claims = [claim("Bayu tinggal di Sleman", "profil"),
                  claim("Proyek Airdrop For All target mainnet", "proyek"),
                  claim("Rahasia keluarga", "profil", privacy="secret")]
        user_md = render_user_md(claims)
        memory_md = render_memory_md(claims)
        self.assertIn("Sleman", user_md)
        self.assertNotIn("Airdrop", user_md)
        self.assertIn("Airdrop", memory_md)
        self.assertNotIn("Rahasia", user_md + memory_md)


class TestClaimStore(unittest.TestCase):
    def test_ingest_load_append_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = ClaimStore(Path(tmp) / "memory" / "claims.jsonl")
            store.ingest([(claim("Kode loker gym Bayu 7319"), "")])
            store.ingest([(claim("Kode loker gym Bayu 9021"),
                           "Kode loker gym Bayu 7319")])
            claims = store.load()
            self.assertEqual(len(claims), 2)   # riwayat dipertahankan
            aktif = [c.text for c in claims if c.status == "active"]
            self.assertEqual(aktif, ["Kode loker gym Bayu 9021"])
            # Baris korup tidak fatal.
            with store.path.open("a", encoding="utf-8") as fh:
                fh.write("ini bukan json\n")
            self.assertEqual(len(store.load()), 2)

    def test_store_search_dan_curated(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = ClaimStore(Path(tmp) / "claims.jsonl")
            store.ingest([(claim("Proyek Web3 Bayu Airdrop For All",
                                 "proyek"), "")])
            self.assertTrue(store.search("project web3", now=NOW))
            self.assertIn("Airdrop", store.curated_block())


class TestIntegrasiLoop(unittest.TestCase):
    def _loop(self, tmp, extractor=None, chat_privacy="personal"):
        store = ClaimStore(Path(tmp) / "claims.jsonl")
        store.ingest([(claim("Proyek Web3 Bayu namanya Airdrop For All",
                             "proyek"), "")])
        llm = MockLLM([{"content": "siap", "tool_calls": []}])
        loop = AgentLoop(llm, ToolPipeline(ToolRegistry()),
                         model_id="mock", system_prompt="persona",
                         memory_store=store, extractor_llm=extractor,
                         chat_id="chat-baru", chat_privacy=chat_privacy)
        return loop, store, llm

    def test_blok_terkurasi_ikut_chat_baru(self):
        with tempfile.TemporaryDirectory() as tmp:
            loop, _store, llm = self._loop(tmp)
            loop.run("halo")
            system = llm.calls[0]["messages"][0]["content"]
            self.assertIn("MEMORI TERKURASI", system)
            self.assertIn("Airdrop For All", system)

    def test_review_pass_menyimpan_fakta_baru(self):
        def extractor(messages, tools):
            return {"content": json.dumps({"claims": [
                {"text": "Bayu latihan gym tiap Selasa dan Jumat",
                 "category": "preferensi", "confidence": 0.9}]}),
                "tool_calls": []}
        with tempfile.TemporaryDirectory() as tmp:
            loop, store, _llm = self._loop(tmp, extractor=extractor)
            hasil = loop.run("ingat ya, saya latihan Selasa Jumat")
            self.assertEqual(hasil["content"], "siap")
            texts = [c.text for c in store.load() if c.status == "active"]
            self.assertIn("Bayu latihan gym tiap Selasa dan Jumat", texts)

    def test_review_gagal_tidak_merusak_jawaban(self):
        def extractor(messages, tools):
            raise RuntimeError("provider mati")
        with tempfile.TemporaryDirectory() as tmp:
            loop, _store, _llm = self._loop(tmp, extractor=extractor)
            self.assertEqual(loop.run("halo")["content"], "siap")

    def test_chat_secret_tidak_diekstrak(self):
        dipanggil = []
        def extractor(messages, tools):
            dipanggil.append(True)
            return {"content": '{"claims": []}', "tool_calls": []}
        with tempfile.TemporaryDirectory() as tmp:
            loop, _store, _llm = self._loop(
                tmp, extractor=extractor, chat_privacy="secret")
            loop.run("halo")
            self.assertEqual(dipanggil, [])

    def test_tanpa_store_perilaku_lama(self):
        llm = MockLLM([{"content": "ok", "tool_calls": []}])
        loop = AgentLoop(llm, ToolPipeline(ToolRegistry()),
                         model_id="mock", system_prompt="persona")
        self.assertEqual(loop.run("halo")["content"], "ok")
        self.assertNotIn("MEMORI", llm.calls[0]["messages"][0]["content"])


if __name__ == "__main__":
    unittest.main()
