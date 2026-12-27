<p align="center">
  <img src="icons/harbour-fishmessage-512.png" alt="FishMessage Icon" width="128" />
</p>

<h1 align="center">FishMessage (Alpha)</h1>

<p align="center">
  Early test builds for <strong>FishMessage</strong> — lightweight native Sailfish OS SMS &amp; MMS messaging app<br/>
  Multi-select &bull; Duplicate Cleanup &bull; Group Messages (E2EE) &bull; Tech-Web OTP &bull; Tech-Calendar Integration
</p>

---

This repository is the **Alpha testing channel** for **FishMessage** (`harbour-fishmessage`). New features, UI updates, and fixes land here first for testing on real Sailfish OS devices before being promoted to the stable repository.

- **Looking for verified, stable releases?** Head over to [ihusky02/FishMessage](https://github.com/ihusky02/FishMessage).
- **Expect rough edges here:** Alpha builds may change quickly while new features are being tested.

## Key Features
- **Automatic system-language interface:** Adapts UI and backend messages across 10 languages (`en`, `pl`, `de`, `fr`, `es`, `it`, `cs`, `fi`, `sv`, `nl`).
- **Multi-select messages & conversations:** Long-press to delete (with Remorse undo) or archive locally (JSON + offline HTML with MMS attachments).
- **Automatic duplicate SMS cleanup:** Removes carrier-retransmitted inbound SMS duplicates via `libcommhistory`.
- **Group Messages (E2EE):** Encrypted group messaging foundation (`AES-256-GCM` + `HKDF-SHA256`) over SMS.
- **Tech-Calendar integration:** Detects Polish/English dates, times, and locations in SMS for one-tap event drafts, plus tappable `.ics` MMS attachment handoff via `org.techsuite.Calendar` D-Bus / `TechSuite.permission` inbox fallback.
- **Hardened SMS OTP handoff for Tech-Web:** Automatically extracts numeric 4–8 digit verification codes with strict allowlist and 120 s TTL.
- **Complete Clean Uninstaller ([`uninstall.sh`](uninstall.sh)):** One-command clean removal of all system files, TechApps plugin, and per-user app settings/archives/cache (without ever touching Sailfish OS's native `commhistory.db`), plus optional `--keep-data`.
- **Inline paperclip (`📎`) safe MMS photo & file pickers (up to 10 MB)** and **Stable / Alpha GitHub auto-updater** (SHA-256 verified).

## Installation

```bash
git clone https://github.com/ihusky02/FishMessage-alpha.git
cd FishMessage-alpha
sh install.sh defaultuser@192.168.2.15
```

## Complete Uninstall (`uninstall.sh`)

Every installation includes a built-in clean uninstaller ([`uninstall.sh`](uninstall.sh)) installed to `/usr/share/harbour-tech-message/uninstall.sh`. By default it removes **everything** belonging to the app — system files, desktop entries, icons, legacy `harbour-fishmessage` remnants, the TechApps Settings plugin (plus the shared TechApps hub if no other TechApps remain), and all per-user settings, E2EE keys, local archives, cache, and Sailjail directories. Sailfish OS's native system SMS/MMS database (`commhistory.db`) is never deleted.

```bash
# Complete clean uninstall directly on Sailfish OS (removes app + all user data/settings/cache):
devel-su sh /usr/share/harbour-tech-message/uninstall.sh

# Or from the cloned repository (local or remote over SSH):
devel-su sh uninstall.sh
sh uninstall.sh defaultuser@192.168.2.15

# Remove only system files while preserving settings, archives, and E2EE keys:
devel-su sh /usr/share/harbour-tech-message/uninstall.sh --keep-data
```

## Built with AI & Vibe Coding

**FishMessage** is actively developed through human-guided **vibe coding** powered by artificial intelligence — specifically **Antigravity**, the agentic AI assistant by Google DeepMind.

## License

Licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** — see [`LICENSE`](LICENSE).
