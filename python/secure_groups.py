#!/usr/bin/env python3
"""secure_groups.py - End-to-End Encrypted Group Chat foundation for Tech-Message.

Zero-dependency cryptographic core (Python 3.8 stdlib + system OpenSSL libcrypto):
- AES-256-GCM AEAD with strict Associated Data binding (FMG1|<group_id>|<epoch>)
- RFC 5869 HKDF-SHA256 per-message key derivation (unique 256-bit key per nonce)
- Forward-compatible FMG1 wire envelope usable over SMS today and internet relays later
- Key epoch rotation (keeps prior epoch keys read-only for history decryption)
- Out-of-band FMG1-INV invite tokens + 64-bit Safety Fingerprints
- Strict 0600 atomic storage with symlink checks and envelope deduplication
"""

from __future__ import annotations

import base64
import ctypes
import ctypes.util
import datetime
import hashlib
import hmac
import json
import os
import re
import secrets
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

# === Constants & Store Locking ===
# Defines app storage paths, FMG1 wire-format regexes, OpenSSL GCM control codes, and thread locking.
# Immutable Tech Suite package identifier — DO NOT CHANGE across releases
TECH_APP_ID = "tech.message.com.pl"
USER_DATA_DIR = Path.home() / ".local" / "share" / "harbour-tech-message"
GROUPS_STORE_FILE = USER_DATA_DIR / "secure_groups.json"

_GROUP_ID_RE = re.compile(r"^[0-9a-f]{8}$")
_FMG1_ENVELOPE_RE = re.compile(r"(FMG1:[0-9a-f]{8}:[0-9]{1,6}:[A-Za-z0-9_-]{36,12000})")
_FMG1_INVITE_RE = re.compile(r"(FMG1-INV:[A-Za-z0-9_-]{24,8192})")
_PHONE_CLEAN_RE = re.compile(r"[^\d+]")
_CTRL_STRIP_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")

_EVP_CTRL_GCM_SET_IVLEN = 0x9
_EVP_CTRL_GCM_GET_TAG = 0x10
_EVP_CTRL_GCM_SET_TAG = 0x11

_STORE_LOCK = threading.Lock()
_LIBCRYPTO: Optional[ctypes.CDLL] = None


# === OpenSSL libcrypto Loader & Encoding Primitives ===
# Loads system libcrypto via ctypes and provides URL-safe Base64 and RFC 5869 HKDF-SHA256 helpers.
def _load_libcrypto() -> ctypes.CDLL:
    global _LIBCRYPTO
    if _LIBCRYPTO is not None:
        return _LIBCRYPTO
    candidates = [
        "libcrypto.so.1.1",
        "libcrypto.so.3",
        "libcrypto.so",
        "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
        "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
        "/usr/lib/libcrypto.46.dylib",
        "/usr/lib/libcrypto.44.dylib",
        "/usr/lib/libcrypto.35.dylib",
    ]
    if os.uname().sysname != "Darwin":
        found = ctypes.util.find_library("crypto")
        if found:
            candidates.append(found)
    last_err: Optional[Exception] = None
    for name in candidates:
        try:
            lib = ctypes.CDLL(name)
            lib.EVP_CIPHER_CTX_new.restype = ctypes.c_void_p
            lib.EVP_CIPHER_CTX_free.argtypes = [ctypes.c_void_p]
            lib.EVP_aes_256_gcm.restype = ctypes.c_void_p
            lib.EVP_EncryptInit_ex.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
            ]
            lib.EVP_EncryptInit_ex.restype = ctypes.c_int
            lib.EVP_EncryptUpdate.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.c_void_p, ctypes.c_int,
            ]
            lib.EVP_EncryptUpdate.restype = ctypes.c_int
            lib.EVP_EncryptFinal_ex.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int),
            ]
            lib.EVP_EncryptFinal_ex.restype = ctypes.c_int
            lib.EVP_DecryptInit_ex.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
            ]
            lib.EVP_DecryptInit_ex.restype = ctypes.c_int
            lib.EVP_DecryptUpdate.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.c_void_p, ctypes.c_int,
            ]
            lib.EVP_DecryptUpdate.restype = ctypes.c_int
            lib.EVP_DecryptFinal_ex.argtypes = [
                ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int),
            ]
            lib.EVP_DecryptFinal_ex.restype = ctypes.c_int
            lib.EVP_CIPHER_CTX_ctrl.argtypes = [
                ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_void_p,
            ]
            lib.EVP_CIPHER_CTX_ctrl.restype = ctypes.c_int
            _LIBCRYPTO = lib
            return lib
        except Exception as exc:
            last_err = exc
    raise RuntimeError(f"OpenSSL libcrypto unavailable: {last_err}")


def _b64u_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def _b64u_decode(s: str) -> bytes:
    pad = "=" * ((4 - (len(s) % 4)) % 4)
    return base64.urlsafe_b64decode((s + pad).encode("ascii"))


def _hkdf_sha256(ikm: bytes, salt: bytes, info: bytes, length: int = 32) -> bytes:
    if not salt:
        salt = b"\x00" * 32
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out = bytearray()
    prev = b""
    counter = 1
    while len(out) < length:
        prev = hmac.new(prk, prev + info + bytes([counter]), hashlib.sha256).digest()
        out.extend(prev)
        counter += 1
    return bytes(out[:length])


# === AES-256-GCM AEAD Cipher & Safety Fingerprints ===
# Implements authenticated encryption, decryption, and 64-bit group key verification fingerprints.
def aead_encrypt(key: bytes, nonce: bytes, plaintext: bytes, aad: bytes) -> Tuple[bytes, bytes]:
    if len(key) != 32 or len(nonce) != 12:
        raise ValueError("AES-256-GCM requires 32-byte key and 12-byte nonce")
    lib = _load_libcrypto()
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError("EVP_CIPHER_CTX_new failed")
    try:
        if lib.EVP_EncryptInit_ex(ctx, lib.EVP_aes_256_gcm(), None, None, None) != 1:
            raise RuntimeError("EVP_EncryptInit_ex(cipher) failed")
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_IVLEN, len(nonce), None) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_IVLEN failed")
        if lib.EVP_EncryptInit_ex(ctx, None, None, key, nonce) != 1:
            raise RuntimeError("EVP_EncryptInit_ex(key/iv) failed")

        aad_len = ctypes.c_int(0)
        if aad:
            if lib.EVP_EncryptUpdate(ctx, None, ctypes.byref(aad_len), aad, len(aad)) != 1:
                raise RuntimeError("EVP_EncryptUpdate(AAD) failed")

        out_buf = ctypes.create_string_buffer(len(plaintext) + 32)
        out_len = ctypes.c_int(0)
        if plaintext:
            if lib.EVP_EncryptUpdate(ctx, out_buf, ctypes.byref(out_len), plaintext, len(plaintext)) != 1:
                raise RuntimeError("EVP_EncryptUpdate(pt) failed")
        ct_main = out_buf.raw[: out_len.value]

        fin_buf = ctypes.create_string_buffer(32)
        fin_len = ctypes.c_int(0)
        if lib.EVP_EncryptFinal_ex(ctx, fin_buf, ctypes.byref(fin_len)) != 1:
            raise RuntimeError("EVP_EncryptFinal_ex failed")
        ct = ct_main + fin_buf.raw[: fin_len.value]

        tag_buf = ctypes.create_string_buffer(16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_GET_TAG, 16, tag_buf) != 1:
            raise RuntimeError("EVP_CTRL_GCM_GET_TAG failed")
        return ct, tag_buf.raw[:16]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def aead_decrypt(key: bytes, nonce: bytes, ciphertext: bytes, tag: bytes, aad: bytes) -> bytes:
    if len(key) != 32 or len(nonce) != 12 or len(tag) != 16:
        raise ValueError("Invalid AES-256-GCM parameters")
    lib = _load_libcrypto()
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError("EVP_CIPHER_CTX_new failed")
    try:
        if lib.EVP_DecryptInit_ex(ctx, lib.EVP_aes_256_gcm(), None, None, None) != 1:
            raise RuntimeError("EVP_DecryptInit_ex(cipher) failed")
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_IVLEN, len(nonce), None) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_IVLEN failed")
        if lib.EVP_DecryptInit_ex(ctx, None, None, key, nonce) != 1:
            raise RuntimeError("EVP_DecryptInit_ex(key/iv) failed")

        aad_len = ctypes.c_int(0)
        if aad:
            if lib.EVP_DecryptUpdate(ctx, None, ctypes.byref(aad_len), aad, len(aad)) != 1:
                raise RuntimeError("EVP_DecryptUpdate(AAD) failed")

        out_buf = ctypes.create_string_buffer(len(ciphertext) + 32)
        out_len = ctypes.c_int(0)
        if ciphertext:
            if lib.EVP_DecryptUpdate(ctx, out_buf, ctypes.byref(out_len), ciphertext, len(ciphertext)) != 1:
                raise RuntimeError("EVP_DecryptUpdate(ct) failed")
        pt_main = out_buf.raw[: out_len.value]

        tag_buf = ctypes.create_string_buffer(tag, 16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_TAG, 16, tag_buf) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_TAG failed")

        fin_buf = ctypes.create_string_buffer(32)
        fin_len = ctypes.c_int(0)
        if lib.EVP_DecryptFinal_ex(ctx, fin_buf, ctypes.byref(fin_len)) != 1:
            raise ValueError("Authentication tag verification failed (tampered or wrong key)")
        return pt_main + fin_buf.raw[: fin_len.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def compute_safety_fingerprint(group_id: str, epoch: int, key_bytes: bytes) -> str:
    digest = hashlib.sha256(
        f"FMG1-FP|{group_id}|{epoch}|".encode("ascii") + key_bytes
    ).hexdigest().upper()
    return f"{digest[0:4]}-{digest[4:8]}-{digest[8:12]}-{digest[12:16]}"


# === Input Sanitization & Atomic Store I/O ===
# Normalizes member lists and reads/writes the 0600-permission JSON store with symlink protection.
def _sanitize_text(s: str, max_len: int = 2000) -> str:
    return _CTRL_STRIP_RE.sub("", str(s or "")).strip()[:max_len]


def _normalize_phone(raw: str) -> str:
    s = str(raw or "").strip()
    if not s:
        return ""
    cleaned = _PHONE_CLEAN_RE.sub("", s)
    if cleaned.startswith("+"):
        cleaned = "+" + cleaned[1:].replace("+", "")
    return cleaned[:24]


def _normalize_members(raw_members: Any) -> List[Dict[str, str]]:
    if isinstance(raw_members, str):
        try:
            parsed = json.loads(raw_members)
        except Exception:
            parsed = [x.strip() for x in re.split(r"[,;\n]+", raw_members) if x.strip()]
    elif isinstance(raw_members, list):
        parsed = raw_members
    else:
        parsed = []

    seen = set()
    out: List[Dict[str, str]] = []
    for item in parsed:
        if isinstance(item, dict):
            phone = _normalize_phone(str(item.get("phone") or ""))
            name = _sanitize_text(str(item.get("name") or phone), max_len=48)
        else:
            phone = _normalize_phone(str(item or ""))
            name = phone
        if not phone or phone in seen:
            continue
        seen.add(phone)
        out.append({"phone": phone, "name": name or phone})
        if len(out) >= 32:
            break
    return out


def _read_store_locked(store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    if os.path.islink(str(store_path)):
        raise ValueError("Refusing to read symlinked secure_groups store")
    if not store_path.is_file():
        return {"v": 1, "groups": {}}
    try:
        data = json.loads(store_path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("groups"), dict):
            return data
    except Exception:
        pass
    return {"v": 1, "groups": {}}


def _write_store_locked(data: Dict[str, Any], store_path: Path = GROUPS_STORE_FILE) -> None:
    store_path.parent.mkdir(parents=True, exist_ok=True)
    if os.path.islink(str(store_path)):
        raise ValueError("Refusing to overwrite symlinked secure_groups store")
    raw = json.dumps(data, ensure_ascii=False, indent=2).encode("utf-8")
    tmp = store_path.with_suffix(f".{os.getpid()}.tmp")
    if os.path.islink(str(tmp)):
        os.unlink(str(tmp))
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, raw)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(str(tmp), 0o600)
    os.replace(str(tmp), str(store_path))


# === Group Lifecycle & Listing API ===
# Lists groups, creates new encrypted groups with fresh 256-bit keys, and fetches group histories.
def _group_public_summary(g: Dict[str, Any]) -> Dict[str, Any]:
    gid = str(g.get("id") or "")
    epoch = int(g.get("epoch") or 1)
    keys = g.get("keys") or {}
    cur_k_b64 = str(keys.get(str(epoch)) or "")
    fp = ""
    if cur_k_b64:
        try:
            fp = compute_safety_fingerprint(gid, epoch, _b64u_decode(cur_k_b64))
        except Exception:
            fp = ""
    msgs = g.get("messages") or []
    last_msg = msgs[-1] if msgs else None
    members = g.get("members") or []
    return {
        "id": gid,
        "name": str(g.get("name") or gid),
        "epoch": epoch,
        "fingerprint": fp,
        "transportMode": str(g.get("transportMode") or "sms"),
        "memberCount": len(members),
        "members": members,
        "messageCount": len(msgs),
        "lastText": str(last_msg.get("text") or "") if last_msg else "",
        "lastSender": str(last_msg.get("sender") or "") if last_msg else "",
        "lastTime": str(last_msg.get("timeStr") or "") if last_msg else "",
        "updatedAt": int(g.get("updatedAt") or 0),
    }


def list_secure_groups(store_path: Path = GROUPS_STORE_FILE) -> List[Dict[str, Any]]:
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        items = [_group_public_summary(g) for g in store["groups"].values()]
    items.sort(key=lambda x: x["updatedAt"], reverse=True)
    return items


def create_secure_group(
    name: str,
    members: Any,
    transport_mode: str = "sms",
    store_path: Path = GROUPS_STORE_FILE,
) -> Dict[str, Any]:
    clean_name = _sanitize_text(name, max_len=48)
    if not clean_name:
        return {"ok": False, "error": "Group name is required"}
    clean_members = _normalize_members(members)
    mode = transport_mode if transport_mode in ("sms", "local") else "sms"

    gid = secrets.token_hex(4)  # 8 hex chars (32-bit group tag; full 256-bit key authenticates)
    key_bytes = secrets.token_bytes(32)
    now_ts = int(time.time())

    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        while gid in store["groups"]:
            gid = secrets.token_hex(4)
        grp = {
            "id": gid,
            "name": clean_name,
            "epoch": 1,
            "keys": {"1": _b64u_encode(key_bytes)},
            "members": clean_members,
            "transportMode": mode,
            "createdAt": now_ts,
            "updatedAt": now_ts,
            "messages": [],
        }
        store["groups"][gid] = grp
        _write_store_locked(store, store_path)
        summary = _group_public_summary(grp)

    return {"ok": True, "group": summary}


def get_secure_group_detail(group_id: str, store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": "Group not found"}
        summary = _group_public_summary(grp)
        msgs = list(grp.get("messages") or [])
    return {"ok": True, "group": summary, "messages": msgs}


# === Message Encryption & FMG1 Envelope Ingestion ===
# Encrypts outgoing messages with per-nonce HKDF keys and decrypts/deduplicates incoming FMG1 envelopes.
def encrypt_secure_group_message(
    group_id: str,
    plaintext: str,
    store_path: Path = GROUPS_STORE_FILE,
) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    clean_text = _sanitize_text(plaintext, max_len=1200)
    if not clean_text:
        return {"ok": False, "error": "Message cannot be empty"}

    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": "Group not found"}
        epoch = int(grp.get("epoch") or 1)
        key_b64 = str((grp.get("keys") or {}).get(str(epoch)) or "")
        if not key_b64:
            return {"ok": False, "error": "Missing active group key"}
        group_key = _b64u_decode(key_b64)

        now_ts = int(time.time())
        nonce = secrets.token_bytes(12)
        aad = f"FMG1|{gid}|{epoch}".encode("ascii")
        msg_key = _hkdf_sha256(group_key, nonce, b"FMG1-MSG|" + aad, length=32)
        inner = json.dumps({"t": clean_text, "ts": now_ts}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        ct, tag = aead_encrypt(msg_key, nonce, inner, aad)
        envelope = f"FMG1:{gid}:{epoch}:{_b64u_encode(nonce + ct + tag)}"
        env_hash = hashlib.sha256(envelope.encode("ascii")).hexdigest()[:16]

        msg_entry = {
            "id": env_hash,
            "direction": "sent",
            "sender": "You",
            "text": clean_text,
            "epoch": epoch,
            "ts": now_ts,
            "timeStr": datetime.datetime.fromtimestamp(now_ts).strftime("%H:%M"),
            "envelopePreview": envelope[:28] + "…",
        }
        msgs = grp.setdefault("messages", [])
        msgs.append(msg_entry)
        if len(msgs) > 300:
            grp["messages"] = msgs[-300:]
        grp["updatedAt"] = now_ts
        _write_store_locked(store, store_path)

        recipients = [m["phone"] for m in (grp.get("members") or []) if m.get("phone")]
        transport_mode = str(grp.get("transportMode") or "sms")

    return {
        "ok": True,
        "groupId": gid,
        "epoch": epoch,
        "envelope": envelope,
        "recipients": recipients,
        "transportMode": transport_mode,
        "message": msg_entry,
    }


def ingest_secure_group_envelope(
    raw_text: str,
    sender_label: str = "",
    store_path: Path = GROUPS_STORE_FILE,
) -> Dict[str, Any]:
    m = _FMG1_ENVELOPE_RE.search(str(raw_text or "").strip())
    if not m:
        return {"ok": False, "error": "No valid FMG1 encrypted envelope found"}
    envelope = m.group(1)
    parts = envelope.split(":", 3)
    if len(parts) != 4:
        return {"ok": False, "error": "Malformed FMG1 envelope"}
    _prefix, gid, epoch_s, blob_b64 = parts
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    try:
        epoch = int(epoch_s)
        if not (1 <= epoch <= 100000):
            raise ValueError("epoch out of range")
        blob = _b64u_decode(blob_b64)
    except Exception:
        return {"ok": False, "error": "Corrupt FMG1 payload encoding"}

    if len(blob) < 12 + 16 + 2:
        return {"ok": False, "error": "FMG1 payload too short"}

    nonce = blob[:12]
    tag = blob[-16:]
    ct = blob[12:-16]
    env_hash = hashlib.sha256(envelope.encode("ascii")).hexdigest()[:16]

    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": f"Unknown group {gid}"}
        key_b64 = str((grp.get("keys") or {}).get(str(epoch)) or "")
        if not key_b64:
            return {"ok": False, "error": f"No key available for epoch {epoch}"}
        group_key = _b64u_decode(key_b64)

        aad = f"FMG1|{gid}|{epoch}".encode("ascii")
        msg_key = _hkdf_sha256(group_key, nonce, b"FMG1-MSG|" + aad, length=32)
        try:
            pt = aead_decrypt(msg_key, nonce, ct, tag, aad)
            inner = json.loads(pt.decode("utf-8"))
        except Exception:
            return {"ok": False, "error": "Decryption or authentication failed (GCM tag mismatch)"}

        text = _sanitize_text(str(inner.get("t") or ""), max_len=1200)
        ts = int(inner.get("ts") or time.time())
        if not text:
            return {"ok": False, "error": "Decrypted payload empty"}

        msgs = grp.setdefault("messages", [])
        for existing in msgs:
            if existing.get("id") == env_hash:
                return {
                    "ok": True,
                    "duplicate": True,
                    "groupId": gid,
                    "groupName": str(grp.get("name") or gid),
                    "message": existing,
                }

        safe_sender = _sanitize_text(sender_label, max_len=40) or "Member"
        msg_entry = {
            "id": env_hash,
            "direction": "received",
            "sender": safe_sender,
            "text": text,
            "epoch": epoch,
            "ts": ts,
            "timeStr": datetime.datetime.fromtimestamp(ts).strftime("%H:%M"),
            "envelopePreview": envelope[:28] + "…",
        }
        msgs.append(msg_entry)
        if len(msgs) > 300:
            grp["messages"] = msgs[-300:]
        grp["updatedAt"] = int(time.time())
        _write_store_locked(store, store_path)
        gname = str(grp.get("name") or gid)

    return {
        "ok": True,
        "duplicate": False,
        "groupId": gid,
        "groupName": gname,
        "message": msg_entry,
    }


# === Invites, Key Rotation & Group Management ===
# Exports/imports FMG1-INV invite tokens, rotates key epochs, switches transport modes, and deletes groups.
def export_secure_group_invite(group_id: str, store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": "Group not found"}
        epoch = int(grp.get("epoch") or 1)
        key_b64 = str((grp.get("keys") or {}).get(str(epoch)) or "")
        if not key_b64:
            return {"ok": False, "error": "Missing group key"}
        fp = compute_safety_fingerprint(gid, epoch, _b64u_decode(key_b64))
        payload = {
            "v": 1,
            "id": gid,
            "n": str(grp.get("name") or gid),
            "e": epoch,
            "k": key_b64,
            "m": [m["phone"] for m in (grp.get("members") or []) if m.get("phone")],
        }
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    token = "FMG1-INV:" + _b64u_encode(raw)
    return {"ok": True, "invite": token, "fingerprint": fp, "epoch": epoch}


def join_secure_group_invite(invite_token: str, store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    m = _FMG1_INVITE_RE.search(str(invite_token or "").strip())
    if not m:
        return {"ok": False, "error": "Invalid FMG1-INV invite token"}
    b64_part = m.group(1).split(":", 1)[1]
    try:
        data = json.loads(_b64u_decode(b64_part).decode("utf-8"))
    except Exception:
        return {"ok": False, "error": "Corrupt invite token"}

    if not isinstance(data, dict) or data.get("v") != 1:
        return {"ok": False, "error": "Unsupported invite version"}
    gid = str(data.get("id") or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID in invite"}
    name = _sanitize_text(str(data.get("n") or gid), max_len=48)
    try:
        epoch = int(data.get("e") or 1)
        if not (1 <= epoch <= 100000):
            raise ValueError("epoch out of range")
        key_b64 = str(data.get("k") or "")
        key_bytes = _b64u_decode(key_b64)
        if len(key_bytes) != 32:
            raise ValueError("key must be 32 bytes")
    except Exception:
        return {"ok": False, "error": "Invalid cryptographic key in invite"}

    members = _normalize_members(data.get("m") or [])
    now_ts = int(time.time())

    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        existing = store["groups"].get(gid)
        if existing:
            existing["name"] = name or existing.get("name") or gid
            keys = existing.setdefault("keys", {})
            keys[str(epoch)] = _b64u_encode(key_bytes)
            if epoch >= int(existing.get("epoch") or 1):
                existing["epoch"] = epoch
            if members:
                existing["members"] = members
            existing["updatedAt"] = now_ts
            grp = existing
        else:
            grp = {
                "id": gid,
                "name": name or gid,
                "epoch": epoch,
                "keys": {str(epoch): _b64u_encode(key_bytes)},
                "members": members,
                "transportMode": "sms",
                "createdAt": now_ts,
                "updatedAt": now_ts,
                "messages": [],
            }
            store["groups"][gid] = grp
        _write_store_locked(store, store_path)
        summary = _group_public_summary(grp)

    return {"ok": True, "group": summary}


def rotate_secure_group_key(group_id: str, store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    new_key = secrets.token_bytes(32)
    now_ts = int(time.time())
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": "Group not found"}
        new_epoch = int(grp.get("epoch") or 1) + 1
        grp.setdefault("keys", {})[str(new_epoch)] = _b64u_encode(new_key)
        grp["epoch"] = new_epoch
        grp["updatedAt"] = now_ts
        _write_store_locked(store, store_path)
        summary = _group_public_summary(grp)
    return {"ok": True, "group": summary}


def set_secure_group_transport(
    group_id: str,
    mode: str,
    store_path: Path = GROUPS_STORE_FILE,
) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid) or mode not in ("sms", "local"):
        return {"ok": False, "error": "Invalid group or transport mode"}
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        grp = store["groups"].get(gid)
        if not grp:
            return {"ok": False, "error": "Group not found"}
        grp["transportMode"] = mode
        _write_store_locked(store, store_path)
        summary = _group_public_summary(grp)
    return {"ok": True, "group": summary}


def delete_secure_group(group_id: str, store_path: Path = GROUPS_STORE_FILE) -> Dict[str, Any]:
    gid = str(group_id or "").strip().lower()
    if not _GROUP_ID_RE.fullmatch(gid):
        return {"ok": False, "error": "Invalid group ID"}
    with _STORE_LOCK:
        store = _read_store_locked(store_path)
        removed = store["groups"].pop(gid, None) is not None
        if removed:
            _write_store_locked(store, store_path)
    return {"ok": True, "removed": removed}
