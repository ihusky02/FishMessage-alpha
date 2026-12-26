#!/usr/bin/env python3
"""Unit tests for Tech-Message -> Tech-Calendar SMS event extraction & handoff."""

import datetime
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "python"))
import techmessage_backend as tm  # noqa: E402


class TestTechMessageCalendarHandoff(unittest.TestCase):
    def test_immutable_app_id(self) -> None:
        self.assertEqual(tm.TECH_APP_ID, "tech.message.com.pl")
        self.assertEqual(tm.APP_NAME, "harbour-tech-message")

    def test_polish_appointment_sms(self) -> None:
        ref = datetime.datetime(2026, 12, 24, 12, 0, 0).timestamp()
        sms = "Przypominamy o wizycie u dentysty 28.12.2026 o 10:30, ul. Kwiatowa 12. https://klinika.example.pl/info"
        draft = tm.extract_calendar_event_from_sms(sms, sender="Dr Kowalski", phone="+48 600 123 456", ref_timestamp=ref)
        self.assertEqual(draft["v"], 1)
        self.assertEqual(draft["action"], "calendar.draft_event")
        self.assertEqual(draft["sourceApp"], "tech-message")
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
        draft = tm.extract_calendar_event_from_sms(sms, sender="Anna", ref_timestamp=ref)
        self.assertEqual(draft["startIso"], "2026-12-25T14:00:00")
        self.assertEqual(draft["endIso"], "2026-12-25T15:30:00")
        self.assertFalse(draft["allDay"])

    def test_inbox_fallback_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            orig_dir = tm.CALENDAR_INBOX_DIR
            orig_file = tm.CALENDAR_INBOX_FILE
            orig_dbus = tm._dispatch_calendar_dbus
            tm.CALENDAR_INBOX_DIR = Path(td)
            tm.CALENDAR_INBOX_FILE = Path(td) / "calendar_draft.json"
            tm._dispatch_calendar_dbus = lambda m, a: (False, "no_dbus_in_test")
            try:
                res = tm.send_sms_to_calendar("Rezerwacja stolika 2026-12-30 19:00", sender="Restauracja", phone="+48111222333")
                self.assertTrue(res["ok"], res)
                self.assertEqual(res["transport"], "inbox")
                self.assertTrue(tm.CALENDAR_INBOX_FILE.is_file())
                written = json.loads(tm.CALENDAR_INBOX_FILE.read_text(encoding="utf-8"))
                self.assertEqual(written["sourceApp"], "tech-message")
                self.assertEqual(written["startIso"], "2026-12-30T19:00:00")
                self.assertIn("ts", written)
            finally:
                tm.CALENDAR_INBOX_DIR = orig_dir
                tm.CALENDAR_INBOX_FILE = orig_file
                tm._dispatch_calendar_dbus = orig_dbus


if __name__ == "__main__":
    unittest.main()
