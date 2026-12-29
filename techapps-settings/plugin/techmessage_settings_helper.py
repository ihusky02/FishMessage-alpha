#!/usr/bin/env python3
"""techmessage_settings_helper.py - Drop-in TechApps Settings plugin helper for Tech-Message."""

from __future__ import annotations

from pathlib import Path
from typing import Any, Dict

# === Storage Paths ===
# Points to Tech-Message user data, update channel configuration, and system installation paths.
TM_DATA = Path.home() / ".local" / "share" / "harbour-tech-message"
TM_CHANNEL = TM_DATA / "update_channel"
TM_META = TM_DATA / "update_check.json"
TM_SYS = Path("/usr/share/harbour-tech-message")


# === Version & Channel Persistence ===
# Reads the active app version and reads or updates the persisted release channel preference.
def _read_ver() -> str:
    for p in (TM_DATA / "runtime" / "VERSION", TM_SYS / "VERSION"):
        try:
            if p.is_file():
                v = p.read_text(encoding="utf-8").strip()
                if v:
                    return v
        except Exception:
            pass
    return "0.1.0"


def _read_channel() -> str:
    try:
        if TM_CHANNEL.is_file():
            v = TM_CHANNEL.read_text(encoding="utf-8").strip().lower()
            if v in ("stable", "alpha"):
                return v
    except Exception:
        pass
    if "-alpha" in _read_ver().lower():
        return "alpha"
    return "stable"


def _write_channel(channel: str) -> str:
    ch = "alpha" if str(channel).strip().lower() == "alpha" else "stable"
    TM_CHANNEL.parent.mkdir(parents=True, exist_ok=True)
    TM_CHANNEL.write_text(ch + "\n", encoding="utf-8")
    if TM_META.is_file():
        try:
            TM_META.unlink()
        except OSError:
            pass
    return ch


# === Public Settings & Summary API ===
# Provides settings read/write endpoints and a compact hub tile summary for the Settings QML page.
def get_settings() -> Dict[str, Any]:
    return {
        "ok": True,
        "version": _read_ver(),
        "updateChannel": _read_channel(),
    }


def save_settings(patch: Dict[str, Any]) -> Dict[str, Any]:
    if isinstance(patch, dict) and "updateChannel" in patch:
        _write_channel(str(patch["updateChannel"]))
    return get_settings()


def get_summary() -> Dict[str, str]:
    tm = get_settings()
    ch = "Alpha" if tm["updateChannel"] == "alpha" else "Stable"
    return {
        "version": tm["version"],
        "summary": f"SMS / E2EE • {ch}",
    }
