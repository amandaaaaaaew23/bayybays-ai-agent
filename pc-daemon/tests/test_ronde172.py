"""Ronde172: browser vault domain/mask/approval."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bays_runtime.browser_vault172 import (
    approval_decision, host_matches, masked_username,
    normalize_domain,
)


class TestRonde172(unittest.TestCase):
    def test_normalize_domain_persis(self):
        self.assertEqual(normalize_domain("GitHub.com"), "github.com")
        self.assertEqual(
            normalize_domain("https://github.com/login"),
            "github.com")
        self.assertEqual(
            normalize_domain("login.github.com."),
            "login.github.com")

    def test_domain_tidak_valid(self):
        for raw in ["", "github", "github..com", "-github.com",
                    "git_hub.com", "github.com@evil.com",
                    "https://", "a.b"]:
            self.assertIsNone(normalize_domain(raw), raw)

    def test_host_harus_persis_anti_phishing(self):
        self.assertTrue(host_matches("github.com", "github.com"))
        self.assertFalse(
            host_matches("login.github.com", "github.com"))
        self.assertFalse(
            host_matches("github.com.evil.com", "github.com"))
        self.assertFalse(host_matches(None, "github.com"))

    def test_mask_username(self):
        self.assertEqual(
            masked_username("bayu@example.com"), "b***@example.com")
        self.assertEqual(masked_username("bayybays"), "b***s")
        self.assertEqual(masked_username("ab"), "***")

    def test_keputusan_approval(self):
        self.assertEqual(approval_decision(None), "no_credential")
        self.assertEqual(
            approval_decision({"auto_approve": False}),
            "needs_approval")
        self.assertEqual(
            approval_decision({"auto_approve": True}), "auto")


if __name__ == "__main__":
    unittest.main()
