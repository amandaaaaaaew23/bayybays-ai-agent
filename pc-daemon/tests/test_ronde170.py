"""Ronde170: directive aksi, klaim palsu, routing model."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime.action_gate170 import (
    is_complex_action, model_route, unsupported_action_claim,
)


class TestRonde170(unittest.TestCase):
    def test_login_browser_tugas_kompleks(self):
        # Bukti device persis yang sebelumnya lolos chat ringan.
        self.assertTrue(is_complex_action(
            [], "login github dengan browser"))
        self.assertTrue(is_complex_action(
            ["browser"], "buka browser dan login github"))
        self.assertTrue(is_complex_action(
            [], "buat website bisnis lengkap"))
        self.assertFalse(is_complex_action([], "halo, apa kabar"))

    def test_routing_model(self):
        self.assertEqual(model_route(True, True, False)[0],
                         "custom")
        self.assertEqual(model_route(True, True, True),
                         ("free", "pin-gratis-eksplisit-user"))
        self.assertEqual(model_route(True, False, False),
                         ("free", "custom-tidak-tersedia"))
        self.assertEqual(model_route(False, True, False)[0],
                         "free")

    def test_klaim_palsu_browser(self):
        claim = ("Halaman login GitHub sudah terbuka: "
                 "https://github.com/login")
        self.assertEqual(
            unsupported_action_claim(claim, []), "browser")
        self.assertIsNone(unsupported_action_claim(
            claim, ["browser_navigate"]))
        # Tool lain tidak membuktikan klaim browser.
        self.assertEqual(unsupported_action_claim(
            claim, ["calculator"]), "browser")

    def test_klaim_website_file_dan_negasi(self):
        self.assertEqual(unsupported_action_claim(
            "Website sudah dibuat, preview menyusul.", []),
            "website")
        self.assertIsNone(unsupported_action_claim(
            "Website sudah dibuat.", ["website_build"]))
        self.assertEqual(unsupported_action_claim(
            "File sudah disimpan.", []), "file")
        self.assertIsNone(unsupported_action_claim(
            "Halaman belum terbuka, saya coba lagi.", []))
        self.assertIsNone(unsupported_action_claim(
            "Berikut langkah manualnya.", []))


if __name__ == "__main__":
    unittest.main()
