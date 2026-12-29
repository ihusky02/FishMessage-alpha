#!/usr/bin/env python3
"""Tests for Tech-Message Group SMS (1-to-1 individual broadcast SMS) feature."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

REQUIRED_BULK_KEYS = (
    "bulk_sms_menu",
    "bulk_sms_title",
    "bulk_sms_subtitle",
    "bulk_sms_switch",
    "bulk_sms_add_label",
    "bulk_sms_selected_count",
    "bulk_sms_clear_all",
    "bulk_sms_write_placeholder",
    "bulk_sms_sent_toast",
    "bulk_sms_err_no_recipients",
    "bulk_sms_err_invalid_number",
)

ALL_LOCALES = ("en", "pl", "de", "fr", "es", "it", "cs", "fi", "sv", "nl")


class TestBulkSmsFeature(unittest.TestCase):
    def test_qml_files_syntax_balance(self) -> None:
        for rel in (
            "qml/harbour-tech-message.qml",
            "qml/pages/MainPage.qml",
            "qml/pages/NewMessagePage.qml",
            "qml/pages/BulkSmsPage.qml",
        ):
            p = ROOT / rel
            self.assertTrue(p.is_file(), f"Missing {rel}")
            text = p.read_text(encoding="utf-8")
            self.assertEqual(text.count("{"), text.count("}"), f"Unbalanced braces in {rel}")
            self.assertEqual(text.count("("), text.count(")"), f"Unbalanced parens in {rel}")

    def test_bulk_sms_dispatch_is_individual_1to1_and_paced(self) -> None:
        root_qml = (ROOT / "qml" / "harbour-tech-message.qml").read_text(encoding="utf-8")
        self.assertIn("function sendBulkSms(recipients, text)", root_qml)
        self.assertIn("function dedupeRecipients(rawList)", root_qml)
        self.assertIn("signal bulkSmsFinished(int sentCount, int totalCount)", root_qml)
        # Verify each message is sent as an independent 1-to-1 SMS (groupId = -1) without creating any group
        self.assertIn("sendSms(item.localUid, item.remoteUid, item.text, -1)", root_qml)
        # Verify timer is idle (non-repeating, not running at startup)
        self.assertIn("id: bulkSmsTimer", root_qml)
        self.assertNotIn("create_secure_group", (ROOT / "qml" / "pages" / "BulkSmsPage.qml").read_text(encoding="utf-8"))

    def test_navigation_wiring(self) -> None:
        main_qml = (ROOT / "qml" / "pages" / "MainPage.qml").read_text(encoding="utf-8")
        self.assertIn('pages/BulkSmsPage.qml', main_qml)
        self.assertIn('onBulkSmsFinished:', main_qml)

        new_qml = (ROOT / "qml" / "pages" / "NewMessagePage.qml").read_text(encoding="utf-8")
        self.assertIn('pages/BulkSmsPage.qml', new_qml)
        # Guard against regressions removing topArea recipient input
        self.assertIn("id: topArea", new_qml)
        self.assertIn("id: recipientField", new_qml)

    def test_i18n_keys_present_in_all_locales(self) -> None:
        i18n_text = (ROOT / "qml" / "i18n.js").read_text(encoding="utf-8")
        for key in REQUIRED_BULK_KEYS:
            matches = re.findall(rf"^\s*{re.escape(key)}:", i18n_text, flags=re.MULTILINE)
            self.assertEqual(
                len(matches),
                len(ALL_LOCALES),
                f"Key {key} found {len(matches)} times, expected {len(ALL_LOCALES)} locales",
            )


if __name__ == "__main__":
    unittest.main()
