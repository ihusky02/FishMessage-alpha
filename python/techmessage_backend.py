#!/usr/bin/env python3
"""techmessage_backend.py - Low-RAM on-demand backend for Tech-Message (Sailfish OS).

Handles only non-realtime tasks so the main QML/C++ commhistory UI uses minimal RAM:
1. Archiving multi-selected SMS/MMS messages (+ streaming MMS attachment copies)
2. Paginated browsing & deletion of archived message batches
3. Inspecting MMS attachment files chosen via the paperclip button (max 10 MB)
4. Scanning safe user directories for ALL photos (Pictures, Screenshots, Camera,
   Downloads, Documents, android_storage, SD card) and providing a strictly
   sandboxed safe-folder file browser that never exposes system directories
5. Checking & installing SHA-256-verified updates from GitHub Releases
   (https://github.com/ihusky02/FishMessage) into ~/.local/share/harbour-tech-message/runtime/
   without requiring root permissions.

Pure Python 3 standard library only (zero extra dependencies, tiny memory footprint).
"""

from __future__ import annotations

import datetime
import hashlib
import html as html_lib
import json
import mimetypes
import os
import re
import shutil
import subprocess
import tarfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

try:
    import pyotherside  # type: ignore
except ImportError:
    pyotherside = None

# === Constants, Paths & File Type Tables ===
# Defines app IDs, allowed update URLs, storage locations, size caps, and media extension sets.
# Immutable Tech Suite package identifier — DO NOT CHANGE across releases
TECH_APP_ID = "tech.message.com.pl"
APP_NAME = "harbour-tech-message"

GITHUB_REPO_STABLE = "ihusky02/FishMessage"
GITHUB_REPO_ALPHA = "ihusky02/FishMessage-alpha"
GITHUB_REPO = GITHUB_REPO_STABLE
ALLOWED_DL_PREFIXES = (
    f"https://github.com/{GITHUB_REPO_STABLE}/",
    f"https://github.com/{GITHUB_REPO_ALPHA}/",
    "https://objects.githubusercontent.com/",
    "https://release-assets.githubusercontent.com/",
)

USER_DATA_DIR = Path.home() / ".local" / "share" / APP_NAME
ARCHIVE_DIR = USER_DATA_DIR / "archive"
RUNTIME_DIR = USER_DATA_DIR / "runtime"
UPDATE_META_FILE = USER_DATA_DIR / "update_check.json"
UPDATE_CHANNEL_FILE = USER_DATA_DIR / "update_channel"
OTP_HANDOFF_FILE = USER_DATA_DIR / "otp_handoff.json"
OTP_TTL_SECONDS = 120
SYS_APP_DIR = Path("/usr/share") / APP_NAME

MAX_ATTACHMENT_BYTES = 10 * 1024 * 1024  # 10 MB maximum attachment size

IMAGE_EXTENSIONS = frozenset({
    ".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".heic", ".heif",
})
VIDEO_EXTENSIONS = frozenset({
    ".mp4", ".mkv", ".webm", ".3gp", ".mov", ".avi", ".m4v",
})
AUDIO_EXTENSIONS = frozenset({
    ".mp3", ".ogg", ".opus", ".flac", ".wav", ".m4a", ".aac", ".amr",
})
DOC_EXTENSIONS = frozenset({
    ".txt", ".md", ".doc", ".docx", ".odt", ".rtf", ".xls", ".xlsx", ".ods",
    ".ppt", ".pptx", ".odp", ".csv", ".vcf", ".ics", ".epub",
})
ARCHIVE_EXTENSIONS = frozenset({
    ".zip", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".7z", ".rar",
})

# Directories that should never be entered even inside safe user folders
SKIP_DIR_NAMES = frozenset({
    ".thumbnails",
    "thumbnails",
    "lost+found",
    "$recycle.bin",
    "system volume information",
    "__pycache__",
})

# Relative paths under SD card / android_storage to skip (app private caches)
SKIP_REL_PREFIXES = (
    "android/data",
    "android/obb",
    "android/media",
)

# === Backend Localization & Version Helpers ===
# Detects the system language, formats fallback backend errors, and manages update channels/versions.
# Lightweight backend error/progress fallback translations (QML also translates via codes)
_BACKEND_MSG: Dict[str, Dict[str, str]] = {
    "en": {
        "not_found": "File not found or inaccessible",
        "empty_file": "Selected file is empty",
        "too_large": "File is too large ({size}). Maximum allowed size is 10 MB.",
        "read_error": "Could not read file",
        "no_messages": "No messages selected",
        "downloading": "Downloading update package...",
        "verifying": "Verifying SHA-256 checksum...",
        "extracting": "Extracting update...",
    },
    "pl": {
        "not_found": "Nie znaleziono pliku lub brak dostępu",
        "empty_file": "Wybrany plik jest pusty",
        "too_large": "Plik jest za duży ({size}). Maksymalny rozmiar to 10 MB.",
        "read_error": "Nie można odczytać pliku",
        "no_messages": "Nie zaznaczono żadnych wiadomości",
        "downloading": "Pobieranie pakietu aktualizacji...",
        "verifying": "Weryfikacja sumy kontrolnej SHA-256...",
        "extracting": "Rozpakowywanie aktualizacji...",
    },
    "de": {
        "not_found": "Datei nicht gefunden oder nicht zugänglich",
        "empty_file": "Ausgewählte Datei ist leer",
        "too_large": "Datei ist zu groß ({size}). Maximal zulässig sind 10 MB.",
        "read_error": "Datei konnte nicht gelesen werden",
        "no_messages": "Keine Nachrichten ausgewählt",
        "downloading": "Update-Paket wird heruntergeladen...",
        "verifying": "SHA-256-Prüfsumme wird überprüft...",
        "extracting": "Update wird entpackt...",
    },
    "fr": {
        "not_found": "Fichier introuvable ou inaccessible",
        "empty_file": "Le fichier sélectionné est vide",
        "too_large": "Le fichier est trop volumineux ({size}). Taille maximale : 10 Mo.",
        "read_error": "Impossible de lire le fichier",
        "no_messages": "Aucun message sélectionné",
        "downloading": "Téléchargement de la mise à jour...",
        "verifying": "Vérification de la somme SHA-256...",
        "extracting": "Extraction de la mise à jour...",
    },
    "es": {
        "not_found": "Archivo no encontrado o inaccesible",
        "empty_file": "El archivo seleccionado está vacío",
        "too_large": "El archivo es demasiado grande ({size}). Tamaño máximo: 10 MB.",
        "read_error": "No se pudo leer el archivo",
        "no_messages": "No hay mensajes seleccionados",
        "downloading": "Descargando paquete de actualización...",
        "verifying": "Verificando suma SHA-256...",
        "extracting": "Extrayendo actualización...",
    },
    "it": {
        "not_found": "File non trovato o inaccessibile",
        "empty_file": "Il file selezionato è vuoto",
        "too_large": "Il file è troppo grande ({size}). Dimensione massima: 10 MB.",
        "read_error": "Impossibile leggere il file",
        "no_messages": "Nessun messaggio selezionato",
        "downloading": "Download dell'aggiornamento...",
        "verifying": "Verifica checksum SHA-256...",
        "extracting": "Estrazione dell'aggiornamento...",
    },
    "cs": {
        "not_found": "Soubor nenalezen nebo není přístupný",
        "empty_file": "Vybraný soubor je prázdný",
        "too_large": "Soubor je příliš velký ({size}). Maximální velikost je 10 MB.",
        "read_error": "Soubor nelze přečíst",
        "no_messages": "Nebyly vybrány žádné zprávy",
        "downloading": "Stahování aktualizace...",
        "verifying": "Ověřování kontrolního součtu SHA-256...",
        "extracting": "Rozbalování aktualizace...",
    },
    "fi": {
        "not_found": "Tiedostoa ei löydy tai siihen ei ole pääsyä",
        "empty_file": "Valittu tiedosto on tyhjä",
        "too_large": "Tiedosto on liian suuri ({size}). Enimmäiskoko on 10 Mt.",
        "read_error": "Tiedostoa ei voitu lukea",
        "no_messages": "Viestejä ei ole valittu",
        "downloading": "Ladataan päivityspakettia...",
        "verifying": "Tarkistetaan SHA-256-tarkistussummaa...",
        "extracting": "Puretaan päivitystä...",
    },
    "sv": {
        "not_found": "Filen hittades inte eller är otillgänglig",
        "empty_file": "Vald fil är tom",
        "too_large": "Filen är för stor ({size}). Högsta tillåtna storlek är 10 MB.",
        "read_error": "Kunde inte läsa filen",
        "no_messages": "Inga meddelanden valda",
        "downloading": "Laddar ner uppdateringspaket...",
        "verifying": "Verifierar SHA-256-kontrollsumma...",
        "extracting": "Packar upp uppdatering...",
    },
    "nl": {
        "not_found": "Bestand niet gevonden of niet toegankelijk",
        "empty_file": "Geselecteerd bestand is leeg",
        "too_large": "Bestand is te groot ({size}). Maximale grootte is 10 MB.",
        "read_error": "Kan bestand niet lezen",
        "no_messages": "Geen berichten geselecteerd",
        "downloading": "Updatepakket downloaden...",
        "verifying": "SHA-256-controlesom verifiëren...",
        "extracting": "Update uitpakken...",
    },
}


def get_system_language() -> str:
    """Detect active Sailfish OS 2-letter UI language code (e.g. 'pl', 'en', 'de')."""
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            code = re.split(r"[_.\-:@]", val)[0].lower()
            if len(code) == 2 and code.isalpha():
                return code
    try:
        locale_conf = Path("/etc/locale.conf")
        if locale_conf.is_file():
            for line in locale_conf.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = line.strip()
                if line.startswith(("LANG=", "LC_MESSAGES=", "LC_ALL=")):
                    raw = line.split("=", 1)[1].strip().strip('"').strip("'")
                    code = re.split(r"[_.\-:@]", raw)[0].lower()
                    if len(code) == 2 and code.isalpha():
                        return code
    except OSError:
        pass
    return "en"


def _t(key: str, **kwargs: Any) -> str:
    lang = get_system_language()
    table = _BACKEND_MSG.get(lang) or _BACKEND_MSG["en"]
    template = table.get(key) or _BACKEND_MSG["en"].get(key) or key
    if kwargs:
        try:
            return template.format(**kwargs)
        except Exception:
            return template
    return template


def _clean_path(url_or_path: str) -> str:
    s = (url_or_path or "").strip()
    if s.startswith("file://"):
        s = s[7:]
    return s


def _parse_ver(v: str) -> Tuple[int, int, int, int, int]:
    s = (v or "").strip().lstrip("vV")
    main_part, _, pre_part = s.partition("-")
    nums = [int(x) for x in re.findall(r"\d+", main_part)[:3]]
    while len(nums) < 3:
        nums.append(0)
    if pre_part:
        pre_nums = [int(x) for x in re.findall(r"\d+", pre_part)]
        return (nums[0], nums[1], nums[2], 0, pre_nums[0] if pre_nums else 0)
    return (nums[0], nums[1], nums[2], 1, 0)


def get_update_channel() -> Dict[str, str]:
    ch = "alpha" if "-alpha" in get_current_version().lower() else "stable"
    try:
        if UPDATE_CHANNEL_FILE.is_file():
            raw = UPDATE_CHANNEL_FILE.read_text(encoding="utf-8", errors="ignore").strip().lower()
            if raw in ("stable", "alpha"):
                ch = raw
    except OSError:
        pass
    repo = GITHUB_REPO_ALPHA if ch == "alpha" else GITHUB_REPO_STABLE
    return {"channel": ch, "repo": repo}


def set_update_channel(channel: str) -> Dict[str, str]:
    ch = "alpha" if str(channel or "").strip().lower() == "alpha" else "stable"
    USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
    UPDATE_CHANNEL_FILE.write_text(ch + "\n", encoding="utf-8")
    try:
        if UPDATE_META_FILE.is_file():
            UPDATE_META_FILE.unlink()
    except OSError:
        pass
    return get_update_channel()


def _read_version_file(p: Path) -> str:
    try:
        if p.is_file():
            return p.read_text(encoding="utf-8", errors="ignore").strip()
    except OSError:
        pass
    return ""


def get_current_version() -> str:
    v_rt = _read_version_file(RUNTIME_DIR / "VERSION")
    if v_rt:
        return v_rt
    v_sys = _read_version_file(SYS_APP_DIR / "VERSION")
    if v_sys:
        return v_sys
    v_local = _read_version_file(Path(__file__).resolve().parent.parent / "VERSION")
    return v_local or "0.2.1"


def _human_size(n: int) -> str:
    if n < 1024:
        return f"{n} B"
    if n < 1024 * 1024:
        return f"{n / 1024.0:.1f} KB"
    return f"{n / (1024.0 * 1024.0):.2f} MB"


# === Sandboxed Safe-Folder Discovery & Image Scanner ===
# Whitelists user media directories without exposing system paths and scans images newest-first.
# --- Sandboxed Safe User Directories (Zero System Folder Exposure) ---

def _safe_roots(home_override: Optional[Path] = None) -> List[Dict[str, Any]]:
    """Build curated list of existing, readable safe user directories ONLY.

    Never includes '/', '/etc', '/usr', '/var', '/home', or any hidden '.*' folder.
    """
    home = home_override if home_override is not None else Path.home()
    candidates: List[Tuple[str, str, Path, bool]] = [
        # (id, folderKey, path, scan_for_images)
        ("pictures", "pictures", home / "Pictures", True),
        ("downloads", "downloads", home / "Downloads", True),
        ("documents", "documents", home / "Documents", True),
        ("dcim", "camera", home / "DCIM", True),
        ("videos", "videos", home / "Videos", False),
        ("music", "music", home / "Music", False),
        ("public", "public", home / "Public", True),
        ("desktop", "desktop", home / "Desktop", True),
        # Sailjail-whitelisted Android / Waydroid shared media directories
        ("android_pictures", "android_pictures", home / "android_storage" / "Pictures", True),
        ("android_dcim", "android_camera", home / "android_storage" / "DCIM", True),
        ("android_downloads", "android_downloads", home / "android_storage" / "Download", True),
        ("android_documents", "android_documents", home / "android_storage" / "Documents", True),
        ("android_videos", "android_videos", home / "android_storage" / "Movies", False),
        ("android_music", "android_music", home / "android_storage" / "Music", False),
    ]

    # Discover mounted removable SD cards only when running against real home
    if home_override is None:
        user_name = home.name
        for media_base in (Path("/run/media") / user_name, Path("/media/sdcard")):
            try:
                if media_base.is_dir():
                    for child in sorted(media_base.iterdir()):
                        if child.name.startswith("."):
                            continue
                        if child.is_dir():
                            candidates.append((f"sd_{child.name}", "sdcard", child, True))
            except OSError:
                pass

    roots: List[Dict[str, Any]] = []
    seen_real: Set[str] = set()
    for root_id, folder_key, path_obj, img_scan in candidates:
        try:
            if not path_obj.is_dir():
                continue
            real = os.path.realpath(str(path_obj))
            # Never allow root '/' or home itself to sneak in via symlink
            if real in ("/", str(home), os.path.realpath(str(home))):
                continue
            if real in seen_real:
                continue
            # Ensure directory is readable inside Sailjail
            with os.scandir(real) as it:
                next(it, None)
            seen_real.add(real)
            roots.append({
                "id": root_id,
                "folderKey": folder_key,
                "name": path_obj.name,
                "path": real,
                "imageScan": img_scan,
            })
        except OSError:
            continue
    return roots


def _is_within_root(real_target: str, real_root: str) -> bool:
    try:
        return os.path.commonpath([real_target, real_root]) == real_root
    except ValueError:
        return False


def _match_safe_root(target_path: str, roots: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """Verify target_path resolves strictly inside one of the allowed safe roots."""
    if not target_path:
        return None
    try:
        real_target = os.path.realpath(target_path)
    except OSError:
        return None
    # Prefer the most specific (longest) matching safe root
    best: Optional[Dict[str, Any]] = None
    for r in roots:
        rp = r["path"]
        if _is_within_root(real_target, rp):
            if best is None or len(rp) > len(best["path"]):
                best = r
    return best


def _has_hidden_segment(real_target: str, real_root: str) -> bool:
    """Return True if any path component below real_root starts with '.' or is blocked."""
    rel = os.path.relpath(real_target, real_root)
    if rel in (".", ""):
        return False
    parts = Path(rel).parts
    for part in parts:
        if part.startswith(".") or part.lower() in SKIP_DIR_NAMES:
            return True
    rel_lower = rel.replace("\\", "/").lower()
    for pref in SKIP_REL_PREFIXES:
        if rel_lower == pref or rel_lower.startswith(pref + "/"):
            return True
    return False


def _classify_image_category(root: Dict[str, Any], rel_dir: str) -> str:
    """Map an image's location to a semantic filter category key."""
    rk = root["folderKey"]
    parts_low = [p.lower() for p in Path(rel_dir).parts if p not in (".", "")]
    if any("screenshot" in p or "zrzut" in p for p in parts_low):
        return "screenshots"
    if any(p in ("camera", "dcim", "aparat") for p in parts_low):
        return "camera"
    if rk in ("pictures", "android_pictures"):
        return "pictures"
    if rk in ("camera", "android_camera"):
        return "camera"
    if rk in ("downloads", "android_downloads"):
        return "downloads"
    if rk in ("documents", "android_documents"):
        return "documents"
    if rk == "sdcard":
        return "sdcard"
    return "other"


def _file_kind(name: str) -> str:
    ext = Path(name).suffix.lower()
    if ext in IMAGE_EXTENSIONS:
        return "image"
    if ext == ".pdf":
        return "pdf"
    if ext in VIDEO_EXTENSIONS:
        return "video"
    if ext in AUDIO_EXTENSIONS:
        return "audio"
    if ext in DOC_EXTENSIONS:
        return "document"
    if ext in ARCHIVE_EXTENSIONS:
        return "archive"
    return "file"


def list_safe_images(
    category_filter: str = "",
    limit: int = 180,
    offset: int = 0,
    home_override: Optional[Path] = None,
) -> Dict[str, Any]:
    """Recursively find ALL images across safe user directories.

    Scans Pictures (including Screenshots & Camera), Downloads, Documents, DCIM,
    Public, Desktop, android_storage media dirs, and mounted SD cards.
    Skips all hidden files/directories (including .thumbnails), system dirs,
    and symlinks escaping safe roots. Sorted newest-first.
    """
    roots = _safe_roots(home_override=home_override)
    all_images: List[Dict[str, Any]] = []
    seen_inodes: Set[Tuple[int, int]] = set()
    category_counts: Dict[str, int] = {}
    max_depth = 8

    for root in roots:
        if not root.get("imageScan"):
            continue
        root_real = root["path"]
        stack: List[Tuple[str, int]] = [(root_real, 0)]
        while stack:
            cur_dir, depth = stack.pop()
            if depth > max_depth:
                continue
            try:
                with os.scandir(cur_dir) as it:
                    for entry in it:
                        name = entry.name
                        if not name or name.startswith("."):
                            continue
                        try:
                            is_dir = entry.is_dir(follow_symlinks=True)
                        except OSError:
                            continue
                        if is_dir:
                            if name.lower() in SKIP_DIR_NAMES:
                                continue
                            try:
                                sub_real = os.path.realpath(entry.path)
                            except OSError:
                                continue
                            if not _is_within_root(sub_real, root_real):
                                continue
                            if _has_hidden_segment(sub_real, root_real):
                                continue
                            stack.append((sub_real, depth + 1))
                            continue

                        ext = os.path.splitext(name)[1].lower()
                        if ext not in IMAGE_EXTENSIONS:
                            continue
                        try:
                            file_real = os.path.realpath(entry.path)
                            if not _is_within_root(file_real, root_real):
                                continue
                            st = os.stat(file_real)
                        except OSError:
                            continue
                        size = int(st.st_size)
                        if size <= 0:
                            continue
                        inode_key = (int(st.st_dev), int(st.st_ino))
                        if inode_key in seen_inodes:
                            continue
                        seen_inodes.add(inode_key)

                        rel_parent = os.path.relpath(os.path.dirname(file_real), root_real)
                        cat = _classify_image_category(root, rel_parent)
                        category_counts[cat] = category_counts.get(cat, 0) + 1
                        rel_display = root["name"] if rel_parent in (".", "") else f"{root['name']}/{rel_parent}"

                        all_images.append({
                            "path": file_real,
                            "name": name,
                            "category": cat,
                            "folderKey": cat,
                            "folderLabel": rel_display,
                            "size": size,
                            "sizeText": _human_size(size),
                            "tooLarge": size > MAX_ATTACHMENT_BYTES,
                            "mtime": float(st.st_mtime),
                        })
            except OSError:
                continue

    # Newest photos first
    all_images.sort(key=lambda item: (-item["mtime"], item["name"].lower()))

    total_all = len(all_images)
    cat_filter = (category_filter or "").strip().lower()
    if cat_filter and cat_filter != "all":
        filtered = [img for img in all_images if img["category"] == cat_filter]
    else:
        filtered = all_images

    start = max(0, int(offset))
    lim = max(1, min(500, int(limit)))
    page_items = filtered[start : start + lim]

    # Ordered category chips (only non-empty categories)
    cat_order = ("screenshots", "camera", "pictures", "downloads", "documents", "sdcard", "other")
    categories = [{"key": "all", "count": total_all}]
    for ck in cat_order:
        cnt = category_counts.get(ck, 0)
        if cnt > 0:
            categories.append({"key": ck, "count": cnt})

    return {
        "ok": True,
        "images": page_items,
        "total": len(filtered),
        "totalAll": total_all,
        "hasMore": (start + len(page_items)) < len(filtered),
        "categories": categories,
    }


# === Safe File Browser & Attachment Validation ===
# Lists directories strictly inside whitelisted user roots and validates selected MMS files up to 10 MB.
def _quick_folder_count(dir_path: str) -> int:
    """Count visible non-hidden items inside a folder (fast, capped)."""
    cnt = 0
    try:
        with os.scandir(dir_path) as it:
            for entry in it:
                if entry.name.startswith("."):
                    continue
                if entry.name.lower() in SKIP_DIR_NAMES:
                    continue
                cnt += 1
                if cnt >= 999:
                    break
    except OSError:
        pass
    return cnt


def list_safe_files(
    dir_path: str = "",
    home_override: Optional[Path] = None,
) -> Dict[str, Any]:
    """Strictly sandboxed safe-folder file browser.

    At root (dir_path == ''), lists ONLY safe user folders (Downloads, Documents,
    Pictures, Videos, Music, Public, android_storage media dirs, SD card).
    NEVER exposes '/', '/etc', '/usr', '/var', '/home', or hidden '.*' entries.
    """
    roots = _safe_roots(home_override=home_override)
    target = _clean_path(dir_path)

    # Safe root view: show only curated user folders
    if not target:
        folders: List[Dict[str, Any]] = []
        for r in roots:
            folders.append({
                "path": r["path"],
                "name": r["name"],
                "folderKey": r["folderKey"],
                "isRoot": True,
                "itemCount": _quick_folder_count(r["path"]),
            })
        return {
            "ok": True,
            "isRoot": True,
            "canGoUp": False,
            "parentPath": "",
            "currentPath": "",
            "currentFolderKey": "",
            "currentName": "",
            "breadcrumb": "",
            "folders": folders,
            "files": [],
        }

    # Validate target strictly resides inside one of our safe roots
    matched_root = _match_safe_root(target, roots)
    if matched_root is None:
        # Refuse any escape attempt (e.g. '/', '/etc', '/home', '..') -> return safe root
        return list_safe_files("", home_override=home_override)

    real_target = os.path.realpath(target)
    root_real = matched_root["path"]

    if not os.path.isdir(real_target) or _has_hidden_segment(real_target, root_real):
        return list_safe_files("", home_override=home_override)

    # Determine safe parent (never goes above safe root; going up from a safe root returns to "")
    if real_target == root_real:
        parent_path = ""
        rel_crumb = ""
    else:
        p = os.path.dirname(real_target)
        parent_path = p if _is_within_root(p, root_real) else ""
        rel_crumb = os.path.relpath(real_target, root_real).replace("\\", "/")

    subfolders: List[Dict[str, Any]] = []
    files: List[Dict[str, Any]] = []

    try:
        with os.scandir(real_target) as it:
            for entry in it:
                name = entry.name
                if not name or name.startswith("."):
                    continue
                try:
                    entry_real = os.path.realpath(entry.path)
                except OSError:
                    continue
                # Prevent symlink escape outside safe root
                if not _is_within_root(entry_real, root_real):
                    continue
                if _has_hidden_segment(entry_real, root_real):
                    continue

                try:
                    is_dir = entry.is_dir(follow_symlinks=True)
                except OSError:
                    continue

                if is_dir:
                    if name.lower() in SKIP_DIR_NAMES:
                        continue
                    subfolders.append({
                        "path": entry_real,
                        "name": name,
                        "folderKey": "screenshots" if "screenshot" in name.lower() else ("camera" if name.lower() in ("camera", "dcim") else ""),
                        "isRoot": False,
                        "itemCount": _quick_folder_count(entry_real),
                    })
                else:
                    try:
                        if not os.path.isfile(entry_real):
                            continue
                        st = os.stat(entry_real)
                    except OSError:
                        continue
                    size = int(st.st_size)
                    kind = _file_kind(name)
                    files.append({
                        "path": entry_real,
                        "name": name,
                        "size": size,
                        "sizeText": _human_size(size),
                        "isEmpty": size <= 0,
                        "tooLarge": size > MAX_ATTACHMENT_BYTES,
                        "isImage": kind == "image",
                        "kind": kind,
                        "mtime": float(st.st_mtime),
                    })
    except OSError:
        pass

    subfolders.sort(key=lambda d: d["name"].lower())
    files.sort(key=lambda f: (-f["mtime"], f["name"].lower()))

    return {
        "ok": True,
        "isRoot": False,
        "canGoUp": True,
        "parentPath": parent_path,
        "currentPath": real_target,
        "currentFolderKey": matched_root["folderKey"],
        "currentName": os.path.basename(real_target),
        "breadcrumb": rel_crumb,
        "folders": subfolders,
        "files": files,
    }


def inspect_attachment(url_or_path: str) -> Dict[str, Any]:
    """Validate and describe a file chosen with the paperclip for MMS sending (max 10 MB)."""
    p = Path(_clean_path(url_or_path))
    if not p.is_file():
        return {"ok": False, "errorCode": "not_found", "error": _t("not_found")}
    try:
        st = p.stat()
        size = int(st.st_size)
    except OSError as exc:
        return {"ok": False, "errorCode": "read_error", "error": str(exc)}
    if size <= 0:
        return {"ok": False, "errorCode": "empty_file", "error": _t("empty_file")}
    if size > MAX_ATTACHMENT_BYTES:
        sz_txt = _human_size(size)
        return {
            "ok": False,
            "errorCode": "too_large",
            "error": _t("too_large", size=sz_txt),
            "size": size,
            "sizeText": sz_txt,
        }
    mime, _ = mimetypes.guess_type(str(p))
    mime = mime or "application/octet-stream"
    is_image = mime.startswith("image/")
    return {
        "ok": True,
        "path": str(p),
        "name": p.name,
        "size": size,
        "sizeText": _human_size(size),
        "maxSizeText": "10 MB",
        "mimeType": mime,
        "isImage": is_image,
        "tooLargeWarning": False,
    }


# === Local Message Archiving & HTML Export ===
# Snapshots selected SMS/MMS batches with copied attachments into JSON/HTML archives and paginates reads.
def _safe_slug(text: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9._-]+", "_", (text or "messages").strip())
    return s.strip("_")[:40] or "messages"


def archive_messages(
    thread_title: str,
    remote_uid: str,
    items: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """Archive selected SMS/MMS messages to ~/.local/share/harbour-tech-message/archive/."""
    if not items:
        return {"ok": False, "errorCode": "no_messages", "error": _t("no_messages")}

    ARCHIVE_DIR.mkdir(parents=True, exist_ok=True)
    now = datetime.datetime.now()
    batch_id = f"{now.strftime('%Y%m%d_%H%M%S')}_{_safe_slug(thread_title or remote_uid)}"
    batch_dir = ARCHIVE_DIR / batch_id
    # Avoid collision if archiving twice within 1 second
    suffix = 1
    while batch_dir.exists():
        suffix += 1
        batch_dir = ARCHIVE_DIR / f"{batch_id}_{suffix}"
    batch_dir.mkdir(parents=True, exist_ok=True)
    att_dir = batch_dir / "attachments"

    normalized: List[Dict[str, Any]] = []
    att_count = 0

    for raw in items:
        ev_id = int(raw.get("eventId") or 0)
        direction = "sent" if str(raw.get("direction", "")).lower() in ("sent", "2", "outbound") else "received"
        text = str(raw.get("freeText") or "")
        subject = str(raw.get("subject") or "")
        ts_str = str(raw.get("startTime") or "")
        remote = str(raw.get("remoteUid") or remote_uid or "")
        copied_atts: List[Dict[str, str]] = []

        for att in raw.get("attachments") or []:
            src_str = _clean_path(str(att.get("path") or ""))
            if not src_str:
                continue
            src = Path(src_str)
            if src.is_file():
                att_dir.mkdir(parents=True, exist_ok=True)
                dst_name = f"{ev_id}_{src.name}"
                dst = att_dir / dst_name
                try:
                    shutil.copy2(str(src), str(dst))
                    copied_atts.append({
                        "file": f"attachments/{dst_name}",
                        "name": src.name,
                        "contentType": str(att.get("contentType") or ""),
                    })
                    att_count += 1
                except OSError:
                    pass

        normalized.append({
            "eventId": ev_id,
            "direction": direction,
            "startTime": ts_str,
            "remoteUid": remote,
            "subject": subject,
            "freeText": text,
            "attachments": copied_atts,
        })

    normalized.sort(key=lambda m: (m.get("startTime") or "", m.get("eventId") or 0))

    meta = {
        "id": batch_dir.name,
        "title": thread_title or remote_uid or "Messages",
        "remoteUid": remote_uid or "",
        "archivedAt": now.strftime("%Y-%m-%d %H:%M:%S"),
        "count": len(normalized),
        "attachmentCount": att_count,
    }

    (batch_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    (batch_dir / "messages.json").write_text(json.dumps(normalized, ensure_ascii=False, indent=2), encoding="utf-8")

    # Also generate lightweight standalone HTML archive
    lang = get_system_language()
    rows = []
    for m in normalized:
        cls = "sent" if m["direction"] == "sent" else "recv"
        body = html_lib.escape(m["freeText"]).replace("\n", "<br>")
        subj = f"<div class='subj'>{html_lib.escape(m['subject'])}</div>" if m["subject"] else ""
        atts_html = ""
        for a in m["attachments"]:
            ct = a.get("contentType", "")
            rel = html_lib.escape(a["file"])
            nm = html_lib.escape(a["name"])
            if ct.startswith("image/"):
                atts_html += f"<div class='att'><img src='{rel}' alt='{nm}'></div>"
            else:
                atts_html += f"<div class='att'><a href='{rel}'>{nm}</a></div>"
        rows.append(
            f"<div class='row {cls}'><div class='bubble {cls}'>{subj}{body}{atts_html}"
            f"<div class='meta'>{html_lib.escape(m['startTime'])}</div></div></div>"
        )

    html_out = (
        f"<!DOCTYPE html><html lang='{html_lib.escape(lang)}'><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        f"<title>Tech-Message — {html_lib.escape(meta['title'])}</title>"
        "<style>body{font-family:sans-serif;background:#11161c;color:#eef3f7;margin:0;padding:16px}"
        ".hdr{margin-bottom:16px;border-bottom:1px solid #2b3844;padding-bottom:10px}"
        ".row{display:flex;margin:8px 0}.row.sent{justify-content:flex-end}"
        ".bubble{max-width:78%;padding:10px 14px;border-radius:16px;line-height:1.35}"
        ".bubble.sent{background:#0b74c8;color:#fff}.bubble.recv{background:#23303d;color:#eef3f7}"
        ".meta{font-size:11px;opacity:.7;margin-top:4px;text-align:right}"
        ".subj{font-weight:700;margin-bottom:4px}.att img{max-width:100%;max-height:320px;border-radius:8px;margin-top:6px}"
        "</style></head><body>"
        f"<div class='hdr'><h2>{html_lib.escape(meta['title'])}</h2>"
        f"<small>{html_lib.escape(meta['remoteUid'])} &middot; {meta['count']} &middot; {meta['archivedAt']}</small></div>"
        + "".join(rows)
        + "</body></html>"
    )
    (batch_dir / "index.html").write_text(html_out, encoding="utf-8")

    return {
        "ok": True,
        "id": batch_dir.name,
        "count": len(normalized),
        "path": str(batch_dir),
    }


def list_archives() -> List[Dict[str, Any]]:
    """Return lightweight metadata list of all archived batches (no message bodies loaded)."""
    out: List[Dict[str, Any]] = []
    if not ARCHIVE_DIR.is_dir():
        return out
    for entry in sorted(ARCHIVE_DIR.iterdir(), reverse=True):
        if not entry.is_dir():
            continue
        meta_file = entry / "meta.json"
        if not meta_file.is_file():
            continue
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
            meta["path"] = str(entry)
            out.append(meta)
        except Exception:
            continue
    return out


def read_archive(archive_id: str, limit: int = 50, offset: int = 0) -> Dict[str, Any]:
    """Read a paginated slice of an archived batch to keep RAM usage minimal."""
    safe_id = os.path.basename(archive_id or "")
    batch_dir = ARCHIVE_DIR / safe_id
    msg_file = batch_dir / "messages.json"
    if not msg_file.is_file():
        return {"ok": False, "messages": [], "total": 0}
    try:
        all_msgs = json.loads(msg_file.read_text(encoding="utf-8"))
        total = len(all_msgs)
        chunk = all_msgs[max(0, int(offset)) : max(0, int(offset)) + max(1, int(limit))]
        for m in chunk:
            for a in m.get("attachments") or []:
                a["absPath"] = str(batch_dir / a.get("file", ""))
        return {"ok": True, "messages": chunk, "total": total, "hasMore": (offset + len(chunk)) < total}
    except Exception as exc:
        return {"ok": False, "error": str(exc), "messages": [], "total": 0}


def delete_archive(archive_id: str) -> bool:
    safe_id = os.path.basename(archive_id or "")
    if not safe_id:
        return False
    target = ARCHIVE_DIR / safe_id
    if target.is_dir():
        try:
            shutil.rmtree(str(target))
            return True
        except OSError:
            return False
    return False


# === GitHub Releases Auto-Updater ===
# Checks Stable/Alpha releases asynchronously, verifies SHA-256 checksums, and swaps user runtime atomically.
# --- GitHub Releases Auto-Updater ---

def _emit(event: str, payload: Dict[str, Any]) -> None:
    if pyotherside is not None:
        try:
            pyotherside.send(event, payload)
        except Exception:
            pass


def _should_auto_check() -> bool:
    try:
        if UPDATE_META_FILE.is_file():
            data = json.loads(UPDATE_META_FILE.read_text(encoding="utf-8"))
            if (time.time() - float(data.get("lastCheck", 0))) < 86400:
                return False
    except Exception:
        pass
    return True


def _save_check_timestamp(latest_tag: str = "") -> None:
    try:
        USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
        UPDATE_META_FILE.write_text(
            json.dumps({"lastCheck": time.time(), "latestTag": latest_tag}),
            encoding="utf-8",
        )
    except OSError:
        pass


def check_update(force: bool = True) -> None:
    """Asynchronously check GitHub Releases for a newer Tech-Message tag."""
    if not force and not _should_auto_check():
        return

    def _worker() -> None:
        cur = get_current_version()
        ch_info = get_update_channel()
        repo = ch_info["repo"]
        channel = ch_info["channel"]
        api_url = (
            f"https://api.github.com/repos/{repo}/releases?per_page=5"
            if channel == "alpha"
            else f"https://api.github.com/repos/{repo}/releases/latest"
        )
        try:
            req = urllib.request.Request(
                api_url,
                headers={
                    "Accept": "application/vnd.github+json",
                    "User-Agent": f"Tech-Message/{cur}",
                },
            )
            with urllib.request.urlopen(req, timeout=10) as resp:
                raw_data = json.loads(resp.read(131072).decode("utf-8", errors="replace"))
            if isinstance(raw_data, list):
                valid = [r for r in raw_data if isinstance(r, dict) and not r.get("draft")]
                data = valid[0] if valid else {}
            else:
                data = raw_data if isinstance(raw_data, dict) else {}
            tag = str(data.get("tag_name") or "").strip()
            notes = str(data.get("body") or "").strip()[:1200]
            html_url = str(data.get("html_url") or f"https://github.com/{repo}/releases")
            dl_url = ""
            sha_url = ""
            for asset in data.get("assets") or []:
                name = str(asset.get("name") or "")
                url = str(asset.get("browser_download_url") or "")
                if name.endswith(".tar.gz") and ("Tech-Message" in name or "FishMessage" in name):
                    dl_url = url
                elif name.endswith(".tar.gz.sha256") and ("Tech-Message" in name or "FishMessage" in name):
                    sha_url = url

            _save_check_timestamp(tag)
            has_upd = bool(tag) and (_parse_ver(tag) > _parse_ver(cur))
            _emit("updateCheckFinished", {
                "ok": True,
                "hasUpdate": has_upd,
                "currentVersion": cur,
                "latestVersion": tag.lstrip("vV") if tag else cur,
                "tag": tag,
                "notes": notes,
                "downloadUrl": dl_url,
                "sha256Url": sha_url,
                "htmlUrl": html_url,
                "channel": channel,
                "repo": repo,
                "error": "",
            })
        except urllib.error.HTTPError as exc:
            _emit("updateCheckFinished", {
                "ok": False,
                "hasUpdate": False,
                "currentVersion": cur,
                "latestVersion": cur,
                "tag": "",
                "notes": "",
                "downloadUrl": "",
                "sha256Url": "",
                "htmlUrl": f"https://github.com/{repo}/releases",
                "channel": channel,
                "repo": repo,
                "error": f"GitHub HTTP {exc.code}",
            })
        except Exception as exc:
            _emit("updateCheckFinished", {
                "ok": False,
                "hasUpdate": False,
                "currentVersion": cur,
                "latestVersion": cur,
                "tag": "",
                "notes": "",
                "downloadUrl": "",
                "sha256Url": "",
                "htmlUrl": f"https://github.com/{repo}/releases",
                "channel": channel,
                "repo": repo,
                "error": str(exc),
            })

    threading.Thread(target=_worker, daemon=True).start()


def _download_streaming(url: str, dst: Path, max_bytes: int = 20 * 1024 * 1024) -> str:
    """Stream download in 32 KB chunks and return SHA-256 hex digest (low RAM)."""
    if not any(url.startswith(p) for p in ALLOWED_DL_PREFIXES):
        raise ValueError("Refused untrusted update download URL")
    h = hashlib.sha256()
    total = 0
    req = urllib.request.Request(url, headers={"User-Agent": f"Tech-Message/{get_current_version()}"})
    with urllib.request.urlopen(req, timeout=30) as resp, dst.open("wb") as out:
        while True:
            chunk = resp.read(32768)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise ValueError("Update archive exceeds safety size limit")
            h.update(chunk)
            out.write(chunk)
    return h.hexdigest()


def install_update(download_url: str, sha256_url: str = "", target_version: str = "") -> None:
    """Download, verify SHA-256, and atomically install update into user runtime dir."""

    def _worker() -> None:
        tmp_dir = USER_DATA_DIR / ".update_tmp"
        try:
            _emit("updateInstallProgress", {"stageKey": "downloading", "stage": _t("downloading")})
            if tmp_dir.exists():
                shutil.rmtree(str(tmp_dir), ignore_errors=True)
            tmp_dir.mkdir(parents=True, exist_ok=True)

            tar_path = tmp_dir / "update.tar.gz"
            actual_sha = _download_streaming(download_url, tar_path)

            if sha256_url:
                _emit("updateInstallProgress", {"stageKey": "verifying", "stage": _t("verifying")})
                sha_path = tmp_dir / "update.sha256"
                _download_streaming(sha256_url, sha_path, max_bytes=4096)
                expected_sha = sha_path.read_text(encoding="utf-8", errors="ignore").strip().split()[0].lower()
                if len(expected_sha) == 64 and actual_sha.lower() != expected_sha:
                    raise ValueError("SHA-256 checksum mismatch!")

            _emit("updateInstallProgress", {"stageKey": "extracting", "stage": _t("extracting")})
            extract_dir = tmp_dir / "extracted"
            extract_dir.mkdir(parents=True, exist_ok=True)
            with tarfile.open(str(tar_path), "r:gz") as tf:
                for member in tf.getmembers():
                    if member.islnk() or member.issym() or member.isdev():
                        continue
                    norm = os.path.normpath(member.name)
                    if norm.startswith("..") or os.path.isabs(norm):
                        raise ValueError(f"Unsafe archive entry: {member.name}")
                    tf.extract(member, path=str(extract_dir))

            src_root = extract_dir
            if not (src_root / "qml").is_dir():
                subdirs = [d for d in extract_dir.iterdir() if d.is_dir() and (d / "qml").is_dir()]
                if not subdirs:
                    raise ValueError("Invalid update archive: missing qml/ directory")
                src_root = subdirs[0]

            if not (src_root / "qml" / "pages" / "ConversationPage.qml").is_file():
                raise ValueError("Invalid update archive: missing qml/pages/ConversationPage.qml")

            staging = USER_DATA_DIR / "runtime.new"
            backup = USER_DATA_DIR / "runtime.old"
            if staging.exists():
                shutil.rmtree(str(staging), ignore_errors=True)
            staging.mkdir(parents=True, exist_ok=True)
            shutil.copytree(str(src_root / "qml"), str(staging / "qml"))
            if (src_root / "python").is_dir():
                shutil.copytree(str(src_root / "python"), str(staging / "python"))
            ver_txt = _read_version_file(src_root / "VERSION") or target_version.lstrip("vV") or get_current_version()
            (staging / "VERSION").write_text(ver_txt + "\n", encoding="utf-8")

            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)
            if RUNTIME_DIR.exists():
                RUNTIME_DIR.rename(backup)
            staging.rename(RUNTIME_DIR)
            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)
            shutil.rmtree(str(tmp_dir), ignore_errors=True)

            _emit("updateInstallFinished", {
                "ok": True,
                "installedVersion": ver_txt,
                "error": "",
            })
        except Exception as exc:
            shutil.rmtree(str(tmp_dir), ignore_errors=True)
            _emit("updateInstallFinished", {
                "ok": False,
                "installedVersion": get_current_version(),
                "error": str(exc),
            })

    threading.Thread(target=_worker, daemon=True).start()


# === SMS OTP Handoff to Tech-Web ===
# Extracts 4-8 digit numeric verification codes and writes a 0600-permission TTL handoff file atomically.
# ============================================================================
# Hardened SMS OTP Handoff -> Tech-Web (strict ^[0-9]{4,8}$ allowlist, 0600, TTL)
# ============================================================================

_OTP_STRICT_RE = re.compile(r"^[0-9]{4,8}$")
_OTP_G_PREFIX_RE = re.compile(r"\bG-([0-9]{4,8})\b")
_OTP_KEYWORDS_RE = re.compile(
    r"(?:kod|code|weryfik|verif|otp|pin|2fa|logow|potwierdz|jednoraz|"
    r"security|has[lł]o|auth|token|passcode|sign[\s-]?in|login|google|bank|blik|autoryz)",
    re.IGNORECASE,
)
_OTP_TOKEN_RE = re.compile(r"(?:^|[\s:.,(\-])([0-9]{4,8})(?=$|[\s.,!?)\-])")
_OTP_SENDER_STRIP_RE = re.compile(r"[^A-Za-z0-9 ._-]+")


def extract_otp_code(text: str) -> str:
    """Extract a strictly numeric 4-8 digit OTP code from verification SMS text."""
    if not isinstance(text, str):
        return ""
    cleaned = text.strip()
    if not cleaned or len(cleaned) > 2000:
        return ""
    if _OTP_STRICT_RE.fullmatch(cleaned):
        return cleaned

    # Explicit Google format: G-123456
    gm = _OTP_G_PREFIX_RE.search(cleaned)
    if gm and _OTP_STRICT_RE.fullmatch(gm.group(1)):
        return gm.group(1)

    if not _OTP_KEYWORDS_RE.search(cleaned):
        return ""

    # Strip URLs and international phone numbers before scanning numeric tokens
    scrubbed = re.sub(r"https?://\S+", " ", cleaned)
    scrubbed = re.sub(r"\+[0-9][0-9\s-]{7,}", " ", scrubbed)
    candidates = _OTP_TOKEN_RE.findall(scrubbed)
    if not candidates:
        return ""

    # Prefer 6-digit OTPs, then 5/7/8/4-digit, deprioritizing calendar years (1900-2099)
    def _rank(tok: str) -> Tuple[int, int]:
        is_year = len(tok) == 4 and 1900 <= int(tok) <= 2099
        pref = 0 if len(tok) == 6 else (1 if len(tok) in (5, 7, 8) else 2)
        return (1 if is_year else 0, pref)

    candidates.sort(key=_rank)
    best = candidates[0]
    return best if _OTP_STRICT_RE.fullmatch(best) else ""


def publish_otp_handoff(raw_text_or_code: str, sender: str = "") -> Dict[str, Any]:
    """Validate and atomically publish a single-use numeric OTP (0600, TTL 120s) for Tech-Web."""
    code = extract_otp_code(str(raw_text_or_code or ""))
    if not _OTP_STRICT_RE.fullmatch(code):
        return {"ok": False, "error": "no_valid_otp"}

    safe_sender = _OTP_SENDER_STRIP_RE.sub("", str(sender or "")).strip()[:24] or "SMS"
    USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
    if os.path.islink(str(OTP_HANDOFF_FILE)):
        return {"ok": False, "error": "unsafe_symlink"}

    payload = {
        "v": 1,
        "code": code,
        "sender": safe_sender,
        "ts": int(time.time()),
        "ttl": OTP_TTL_SECONDS,
    }
    raw_bytes = json.dumps(payload, separators=(",", ":"), ensure_ascii=True).encode("ascii")
    tmp_path = USER_DATA_DIR / f".otp_handoff.{os.getpid()}.tmp"
    try:
        if os.path.islink(str(tmp_path)):
            os.unlink(str(tmp_path))
        fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, raw_bytes)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.chmod(str(tmp_path), 0o600)
        os.replace(str(tmp_path), str(OTP_HANDOFF_FILE))
    except OSError as exc:
        try:
            if tmp_path.exists():
                tmp_path.unlink()
        except OSError:
            pass
        return {"ok": False, "error": str(exc)}

    return {"ok": True, "code": code, "sender": safe_sender, "ttl": OTP_TTL_SECONDS}


# === Secure E2EE Group Chat Facade ===
# Lazy-loads secure_groups.py on demand so cryptographic modules stay out of RAM until used.
# ============================================================================
# 6. Secure E2EE Group Chats (AES-256-GCM + HKDF-SHA256)
# ============================================================================

def _sg():
    import secure_groups
    return secure_groups


def list_secure_groups() -> List[Dict[str, Any]]:
    return _sg().list_secure_groups()


def create_secure_group(name: str, members: Any, transport_mode: str = "sms") -> Dict[str, Any]:
    return _sg().create_secure_group(name, members, transport_mode)


def get_secure_group_detail(group_id: str) -> Dict[str, Any]:
    return _sg().get_secure_group_detail(group_id)


def encrypt_secure_group_message(group_id: str, plaintext: str) -> Dict[str, Any]:
    return _sg().encrypt_secure_group_message(group_id, plaintext)


def ingest_secure_group_envelope(raw_text: str, sender_label: str = "") -> Dict[str, Any]:
    return _sg().ingest_secure_group_envelope(raw_text, sender_label)


def export_secure_group_invite(group_id: str) -> Dict[str, Any]:
    return _sg().export_secure_group_invite(group_id)


def join_secure_group_invite(invite_token: str) -> Dict[str, Any]:
    return _sg().join_secure_group_invite(invite_token)


def rotate_secure_group_key(group_id: str) -> Dict[str, Any]:
    return _sg().rotate_secure_group_key(group_id)


def set_secure_group_transport(group_id: str, mode: str) -> Dict[str, Any]:
    return _sg().set_secure_group_transport(group_id, mode)


def delete_secure_group(group_id: str) -> Dict[str, Any]:
    return _sg().delete_secure_group(group_id)


# === Tech-Calendar Event Extraction & Intent Dispatch ===
# Parses dates, times, titles, and locations from SMS or .ics files and delivers drafts via D-Bus or inbox fallback.
# ============================================================================
# 7. Tech-Calendar Integration (TechSuite Universal Intent calendar.draft_event v1)
# ============================================================================

CALENDAR_INBOX_DIR = Path.home() / "Documents" / ".techsuite"
CALENDAR_INBOX_FILE = CALENDAR_INBOX_DIR / "calendar_draft.json"
CALENDAR_INBOX_TTL = 300

_CAL_ISO_DATE_RE = re.compile(r"\b(20[2-9]\d)-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])\b")
_CAL_EU_DATE_RE = re.compile(r"\b(0?[1-9]|[12]\d|3[01])[./-](0?[1-9]|1[0-2])(?:[./-](20[2-9]\d|\d{2}))?\b")
_CAL_TIME_RANGE_RE = re.compile(
    r"(?:(?:godz\.?|o|at)\s*)?\b([01]?\d|2[0-3])[:.]([0-5]\d)\s*(?:[-–—]|do|to)\s*([01]?\d|2[0-3])[:.]([0-5]\d)\b",
    re.IGNORECASE,
)
_CAL_TIME_SINGLE_RE = re.compile(
    r"(?:(?:godz\.?|o|at)\s*)?\b([01]?\d|2[0-3]):([0-5]\d)\b|\b(?:godz\.?|o|at)\s+([01]?\d|2[0-3])(?:[.:]([0-5]\d))?\b",
    re.IGNORECASE,
)
_CAL_URL_RE = re.compile(r"https?://[^\s<>\"')]+", re.IGNORECASE)
_CAL_CTRL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]+")

_CAL_RELATIVE_DAYS = (
    (re.compile(r"\bpojutrze\b", re.IGNORECASE), 2),
    (re.compile(r"\b(?:jutro|tomorrow)\b", re.IGNORECASE), 1),
    (re.compile(r"\b(?:dzis|dziś|dzisiaj|today)\b", re.IGNORECASE), 0),
)

_CAL_WEEKDAYS = (
    (re.compile(r"\b(?:poniedzia[lł]ek|monday)\b", re.IGNORECASE), 0),
    (re.compile(r"\b(?:wtorek|tuesday)\b", re.IGNORECASE), 1),
    (re.compile(r"\b(?:[sś]rod[aę]|wednesday)\b", re.IGNORECASE), 2),
    (re.compile(r"\b(?:czwartek|thursday)\b", re.IGNORECASE), 3),
    (re.compile(r"\b(?:pi[aą]tek|friday)\b", re.IGNORECASE), 4),
    (re.compile(r"\b(?:sobot[aę]|saturday)\b", re.IGNORECASE), 5),
    (re.compile(r"\b(?:niedziel[aę]|sunday)\b", re.IGNORECASE), 6),
)

_CAL_TITLE_HINTS = (
    (re.compile(r"\b(?:dentyst\w*|stomatolog\w*|dentist)\b", re.IGNORECASE), "Wizyta u dentysty"),
    (re.compile(r"\b(?:lekarz\w*|przychodni\w*|klinik\w*|doctor|clinic)\b", re.IGNORECASE), "Wizyta lekarska"),
    (re.compile(r"\b(?:wizyt\w*|appointment)\b", re.IGNORECASE), "Wizyta"),
    (re.compile(r"\b(?:spotkani\w*|meeting)\b", re.IGNORECASE), "Spotkanie"),
    (re.compile(r"\b(?:rezerwacj\w*|booking|reservation)\b", re.IGNORECASE), "Rezerwacja"),
    (re.compile(r"\b(?:lot\b|flight|odpraw\w*)\b", re.IGNORECASE), "Lot"),
    (re.compile(r"\b(?:poci[aą]g\w*|train|pkp|intercity)\b", re.IGNORECASE), "Podróż pociągiem"),
    (re.compile(r"\b(?:kurier\w*|paczk\w*|inpost|dhl|dpd|ups|delivery)\b", re.IGNORECASE), "Dostawa paczki"),
    (re.compile(r"\b(?:odbi[oó]r\w*|pickup)\b", re.IGNORECASE), "Odbiór"),
)

_CAL_LOCATION_RE = re.compile(
    r"\b((?:ul\.?|al\.?|pl\.?|os\.?)\s+[A-ZĄĆĘŁŃÓŚŹŻa-ząćęłńóśźż0-9.-]+(?:\s+[A-ZĄĆĘŁŃÓŚŹŻa-ząćęłńóśźż0-9/-]+){0,3})",
    re.UNICODE,
)


def extract_calendar_event_from_sms(
    text: str,
    sender: str = "",
    phone: str = "",
    ref_timestamp: Optional[float] = None,
) -> Dict[str, Any]:
    """Extract a TechSuite calendar.draft_event (v1) payload from an SMS message."""
    now_dt = (
        datetime.datetime.fromtimestamp(ref_timestamp)
        if ref_timestamp is not None
        else datetime.datetime.now()
    )
    raw = _CAL_CTRL_RE.sub("", str(text or "").replace("\r\n", "\n").replace("\r", "\n")).strip()
    clean_sender = re.sub(r"[\x00-\x1f\x7f]+", " ", str(sender or "")).strip()[:80]
    clean_phone = re.sub(r"[^0-9+\-\s()]+", "", str(phone or "")).strip()[:32]

    # Strip URLs before scanning dates/times so URL numbers do not false-match
    url_match = _CAL_URL_RE.search(raw)
    source_url = url_match.group(0).rstrip(".,;)") if url_match else ""
    scrubbed = _CAL_URL_RE.sub(" ", raw)

    # 1. Extract date
    ev_date: Optional[datetime.date] = None
    m_iso = _CAL_ISO_DATE_RE.search(scrubbed)
    if m_iso:
        try:
            ev_date = datetime.date(int(m_iso.group(1)), int(m_iso.group(2)), int(m_iso.group(3)))
        except ValueError:
            ev_date = None

    if ev_date is None:
        m_eu = _CAL_EU_DATE_RE.search(scrubbed)
        if m_eu:
            day = int(m_eu.group(1))
            month = int(m_eu.group(2))
            yr_raw = m_eu.group(3)
            if yr_raw:
                year = int(yr_raw) if len(yr_raw) == 4 else (2000 + int(yr_raw))
            else:
                year = now_dt.year
            try:
                cand = datetime.date(year, month, day)
                if not yr_raw and cand < (now_dt.date() - datetime.timedelta(days=7)):
                    cand = datetime.date(year + 1, month, day)
                ev_date = cand
            except ValueError:
                ev_date = None

    if ev_date is None:
        for pat, delta_days in _CAL_RELATIVE_DAYS:
            if pat.search(scrubbed):
                ev_date = now_dt.date() + datetime.timedelta(days=delta_days)
                break

    if ev_date is None:
        for pat, target_wd in _CAL_WEEKDAYS:
            if pat.search(scrubbed):
                delta = (target_wd - now_dt.weekday()) % 7
                if delta == 0:
                    delta = 7
                ev_date = now_dt.date() + datetime.timedelta(days=delta)
                break

    # 2. Extract time or time range
    start_time: Optional[Tuple[int, int]] = None
    end_time: Optional[Tuple[int, int]] = None
    m_rng = _CAL_TIME_RANGE_RE.search(scrubbed)
    if m_rng:
        start_time = (int(m_rng.group(1)), int(m_rng.group(2)))
        end_time = (int(m_rng.group(3)), int(m_rng.group(4)))
    else:
        m_tm = _CAL_TIME_SINGLE_RE.search(scrubbed)
        if m_tm:
            if m_tm.group(1) is not None:
                start_time = (int(m_tm.group(1)), int(m_tm.group(2)))
            elif m_tm.group(3) is not None:
                start_time = (int(m_tm.group(3)), int(m_tm.group(4) or 0))

    if start_time is not None and ev_date is None:
        ev_date = now_dt.date()
        if (start_time[0], start_time[1]) < (now_dt.hour, now_dt.minute):
            ev_date = ev_date + datetime.timedelta(days=1)

    # 3. Build ISO timestamps
    start_iso = ""
    end_iso = ""
    all_day = False
    if ev_date is not None:
        if start_time is not None:
            start_dt = datetime.datetime(ev_date.year, ev_date.month, ev_date.day, start_time[0], start_time[1])
            start_iso = start_dt.strftime("%Y-%m-%dT%H:%M:00")
            if end_time is not None:
                end_dt = datetime.datetime(ev_date.year, ev_date.month, ev_date.day, end_time[0], end_time[1])
                if end_dt <= start_dt:
                    end_dt = start_dt + datetime.timedelta(hours=1)
            else:
                end_dt = start_dt + datetime.timedelta(hours=1)
            end_iso = end_dt.strftime("%Y-%m-%dT%H:%M:00")
        else:
            all_day = True
            start_iso = ev_date.strftime("%Y-%m-%d")
            end_iso = ev_date.strftime("%Y-%m-%d")

    # 4. Smart title & location
    title = ""
    for pat, label in _CAL_TITLE_HINTS:
        if pat.search(scrubbed):
            title = f"{label} — {clean_sender}" if clean_sender else label
            break
    if not title:
        first_line = raw.split("\n", 1)[0].strip()
        if clean_sender and first_line:
            title = f"{clean_sender}: {first_line[:60]}"
        elif first_line:
            title = first_line[:80]
        elif clean_sender:
            title = f"SMS: {clean_sender}"
        else:
            title = "SMS"

    loc_m = _CAL_LOCATION_RE.search(scrubbed)
    location = loc_m.group(1).strip(" .,;") if loc_m else ""

    header_parts = []
    if clean_sender:
        header_parts.append(f"SMS: {clean_sender}")
    if clean_phone and clean_phone != clean_sender:
        header_parts.append(clean_phone)
    header = " (" + " • ".join(header_parts) + ")" if header_parts else ""
    description = (f"Tech-Message{header}\n\n{raw}" if raw else f"Tech-Message{header}").strip()[:3500]

    payload: Dict[str, Any] = {
        "v": 1,
        "action": "calendar.draft_event",
        "sourceApp": "tech-message",
        "sourceLabel": clean_sender or clean_phone or "SMS",
        "title": title[:160],
        "location": location[:200],
        "description": description,
        "allDay": all_day,
        "sourceRef": {
            "url": source_url,
            "phone": clean_phone,
        },
    }
    if start_iso:
        payload["startIso"] = start_iso
    if end_iso:
        payload["endIso"] = end_iso
    if not all_day and start_iso:
        payload["reminderMinutes"] = 30

    return payload


def _write_calendar_inbox_fallback(payload: Dict[str, Any]) -> Tuple[bool, str]:
    """Atomically write hardened single-use draft fallback in ~/Documents/.techsuite/."""
    try:
        CALENDAR_INBOX_DIR.mkdir(parents=True, exist_ok=True)
        if os.path.islink(str(CALENDAR_INBOX_FILE)):
            return (False, "unsafe_symlink")
        enriched = dict(payload)
        enriched["ts"] = int(time.time())
        enriched["ttl"] = CALENDAR_INBOX_TTL
        raw_bytes = json.dumps(enriched, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        tmp_path = CALENDAR_INBOX_DIR / f".calendar_draft.{os.getpid()}.tmp"
        if os.path.islink(str(tmp_path)):
            os.unlink(str(tmp_path))
        fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, raw_bytes)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.chmod(str(tmp_path), 0o600)
        os.replace(str(tmp_path), str(CALENDAR_INBOX_FILE))
        return (True, "")
    except OSError as exc:
        return (False, str(exc))


def _dispatch_calendar_dbus(method: str, arg_str: str) -> Tuple[bool, str]:
    if shutil.which("dbus-send") is None:
        return (False, "dbus-send unavailable")
    try:
        proc = subprocess.run(
            [
                "dbus-send",
                "--session",
                "--type=method_call",
                "--print-reply",
                "--dest=org.techsuite.Calendar",
                "/calendar",
                f"org.techsuite.Calendar.{method}",
                f"string:{arg_str}",
            ],
            capture_output=True,
            text=True,
            timeout=5,
        )
        if proc.returncode == 0:
            return (True, "")
        return (False, (proc.stderr or proc.stdout or f"rc={proc.returncode}").strip())
    except Exception as exc:
        return (False, str(exc))


def send_sms_to_calendar(text: str, sender: str = "", phone: str = "") -> Dict[str, Any]:
    """Extract an event draft from SMS text and dispatch it to Tech-Calendar."""
    payload = extract_calendar_event_from_sms(text, sender=sender, phone=phone)
    payload_json = json.dumps(payload, separators=(",", ":"), ensure_ascii=False)

    ok, err = _dispatch_calendar_dbus("draftEvent", payload_json)
    if ok:
        return {"ok": True, "transport": "dbus", "title": payload["title"], "startIso": payload.get("startIso", "")}

    fb_ok, fb_err = _write_calendar_inbox_fallback(payload)
    if fb_ok:
        return {
            "ok": True,
            "transport": "inbox",
            "title": payload["title"],
            "startIso": payload.get("startIso", ""),
            "dbusError": err,
        }
    return {"ok": False, "error": fb_err or err or "calendar_dispatch_failed"}


def send_ics_to_calendar(file_path: str) -> Dict[str, Any]:
    """Dispatch an MMS .ics attachment path to Tech-Calendar."""
    raw_path = str(file_path or "").strip()
    if not raw_path or not os.path.isfile(raw_path):
        return {"ok": False, "error": "ics_not_found"}

    ok, err = _dispatch_calendar_dbus("importIcsFile", raw_path)
    if ok:
        return {"ok": True, "transport": "dbus", "path": raw_path}

    fb_ok, fb_err = _write_calendar_inbox_fallback({
        "v": 1,
        "action": "calendar.draft_event",
        "sourceApp": "tech-message",
        "icsPath": raw_path,
    })
    if fb_ok:
        return {"ok": True, "transport": "inbox", "path": raw_path, "dbusError": err}
    return {"ok": False, "error": fb_err or err or "calendar_dispatch_failed"}
