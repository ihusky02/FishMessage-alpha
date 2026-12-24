#!/usr/bin/env python3
"""Unit tests for FishMessage -> Tech-Calendar SMS event extraction & handoff."""

import datetime
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "python"))
import fishmessage_backend as fm  # noqa: E402


class TestFishMessageCalendarHandoff(unittest.TestCase):
    def test_polish_appointment_sms(self) -> None:
        ref = datetime.datetime(2026, 12, 24, 12, 0, 0).timestamp()
        sms = "Przypominamy o wizycie u dentysty 28.12.2026 o 10:30, ul. Kwiatowa 12. https://klinika.example.pl/info"
        draft = fm.extract_calendar_event_from_sms(sms, sender="Dr Kowalski", phone="+48 600 123 456", ref_timestamp=ref)
        self.assertEqual(draft["v"], 1)
        self.assertEqual(draft["action"], "calendar.draft_event")
        self.assertEqual(draft["sourceApp"], "fishmessage")
        self.assertEqual(draft["sourceLabel"], "Dr Kowalski")
        self.assertIn("dentysty", draft["title"].lower())
        self.assertEqual(draft["startIso"], "2026-12-28T10:30:00")
        self.assertEqual(draft["endIso"], "2026-12-28T11:30:00")
        self.assertFalse(draft["allDay"])
        self.assertIn("ul. Kwiatowa 12", draft["location"])
        self.assertEqual(draft["sourceRef"]["url"], "https://klinika.example.pl/info")
        self.assertEqual(draft["sourceRef"]["phone"], "+48 600 123 456")
        self.assertEqual(draft["reminderMinutes"], 30)

    def test_relative_tomorrow_and_time_range(self) -> None:
        ref = datetime.datetime(2026, 12, 24, 15, 0, 0).timestamp()
        sms = "Spotkanie projektowe jutro 14:00-15:30"
        draft = fm.extract_calendar_event_from_sms(sms, sender="Anna", ref_timestamp=ref)
        self.assertEqual(draft["startIso"], "2026-12-25T14:00:00")
        self.assertEqual(draft["endIso"], "2026-12-25T15:30:00")
        self.assertFalse(draft["allDay"])

    def test_inbox_fallback_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            orig_dir = fm.CALENDAR_INBOX_DIR
            orig_file = fm.CALENDAR_INBOX_FILE
            orig_dbus = fm._dispatch_calendar_dbus
            fm.CALENDAR_INBOX_DIR = Path(td)
            fm.CALENDAR_INBOX_FILE = Path(td) / "calendar_draft.json"
            fm._dispatch_calendar_dbus = lambda m, a: (False, "no_dbus_in_test")
            try:
                res = fm.send_sms_to_calendar("Rezerwacja stolika 2026-12-30 19:00", sender="Restauracja", phone="+48111222333")
                self.assertTrue(res["ok"], res)
                self.assertEqual(res["transport"], "inbox")
                self.assertTrue(fm.CALENDAR_INBOX_FILE.is_file())
                written = json.loads(fm.CALENDAR_INBOX_FILE.read_text(encoding="utf-8"))
                self.assertEqual(written["sourceApp"], "fishmessage")
                self.assertEqual(written["startIso"], "2026-12-30T19:00:00")
                self.assertIn("ts", written)
            finally:
                fm.CALENDAR_INBOX_DIR = orig_dir
                fm.CALENDAR_INBOX_FILE = orig_file
                fm._dispatch_calendar_dbus = orig_dbus


if __name__ == "__main__":
    unittest.main()
