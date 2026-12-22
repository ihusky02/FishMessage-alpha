<p align="center">
  <img src="icons/harbour-fishmessage-512.png" alt="FishMessage Icon" width="128" />
</p>

<h1 align="center">FishMessage</h1>

<p align="center">
  <strong>Lightweight native Sailfish OS SMS &amp; MMS messaging app</strong><br/>
  Multi-select Delete &amp; Archive &bull; Inline Paperclip MMS Picker &bull; Low-RAM C++ Models &bull; GitHub Auto-Update
</p>

---

## Overview

**FishMessage** (`harbour-fishmessage`) is a fast, memory-efficient native Sailfish OS Silica messaging client built directly on Sailfish OS's native `libcommhistory`, `Telepathy`, and `MmsHelper` C++ modules.

### Key Features
- **Automatic system-language interface:** Automatically adapts the entire UI and backend status messages to your active Sailfish OS system language (`en`, `pl`, `de`, `fr`, `es`, `it`, `cs`, `fi`, `sv`, `nl`, with English fallback).
- **Multi-select messages & conversations:** Long-press any message (or use the pulley menu) to select as many individual SMS/MMS messages or entire threads as you want, then **delete** them in one action (with 5-second Remorse undo) or **archive** them locally.
- **Automatic duplicate SMS cleanup:** Automatically detects and removes carrier-retransmitted inbound duplicate SMS messages (and automated retry bursts) via native `libcommhistory` C++ APIs, with a manual **Remove duplicate SMS** action in the pulley menu.
- **Local archiving (copy or archive & remove):** Saves selected messages—including copied MMS attachments—into `~/.local/share/harbour-fishmessage/archive/` as clean JSON + standalone offline HTML, browsable right inside **FishMessage → Archived messages**.
- **Inline paperclip (`📎`) safe MMS photo & file pickers (up to 10 MB):** Tap the paperclip icon directly inside the text input bar to browse **all photos** across safe user folders (`Pictures`, `Screenshots`, `Camera`, `Downloads`, `Documents`, `android_storage`, SD card) with category filter chips, or pick any other file from a strictly sandboxed **user-folder-only file browser** that never exposes system directories or hidden dotfiles (max **10 MB**).
- **Optimized for low RAM usage:**
  - Uses Sailfish OS's native C++ `CommGroupManager` and `CommConversationModel` with background threads and lazy pagination (`50` messages per chunk, load more on demand).
  - Caps MMS thumbnail decoding (`sourceSize: 360×360`, `asynchronous: true`, `cache: false`) and trims `ListView` cache buffers.
  - Loads the pure-stdlib Python helper (`fishmessage_backend.py`) **lazily on demand** (only when archiving, inspecting an attachment, or checking updates—zero Python heap during normal messaging).
- **Built-in GitHub auto-updater:** Checks `ihusky02/FishMessage` GitHub Releases for new tags, verifies SHA-256 checksums, and atomically installs updates into `~/.local/share/harbour-fishmessage/runtime/` without requiring root privileges.

## Installation

### From a Linux PC over USB / SSH
```bash
git clone https://github.com/ihusky02/FishMessage.git
cd FishMessage
chmod +x install.sh
./install.sh root@192.168.2.15
```

### Directly on Sailfish OS
```bash
cd FishMessage
chmod +x install.sh
devel-su ./install.sh
```

### Updating
Open **FishMessage → Pull down → Updates & About → Check for updates** and tap **Download & install** whenever a new release tag is published on GitHub.

## Built with AI & Vibe Coding

**FishMessage** is actively developed through human-guided **vibe coding** powered by artificial intelligence — specifically **Antigravity**, the agentic AI assistant by Google DeepMind. Architecture, iterative feature design, debugging, and live hardware testing on Sailfish OS are carried out collaboratively between the project author and AI, with every release tested directly on real hardware before shipping.

## License

Licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** — see [`LICENSE`](LICENSE).
