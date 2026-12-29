#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# uninstall.sh - Complete, clean uninstaller for Tech-Message (harbour-tech-message)
#
# By default, performs a COMPLETE clean uninstall: removes both system files
# (/usr/share, desktop entry, icons, TechApps Settings plugin, legacy FishMessage
# entries) AND all per-user Tech-Message settings, E2EE keys, local archives,
# cache, and Sailjail directories.
# Note: Sailfish OS's native system SMS/MMS database (commhistory.db) is NEVER deleted.
#
# Usage:
#   Directly on phone (complete clean uninstall):
#     devel-su sh uninstall.sh
#     devel-su sh /usr/share/harbour-tech-message/uninstall.sh
#
#   Keep user settings, archives & E2EE keys:
#     devel-su sh uninstall.sh --keep-data
#
#   From PC over SSH:
#     sh uninstall.sh defaultuser@192.168.2.15
#     sh uninstall.sh defaultuser@192.168.2.15 --keep-data
set -eu

APP_NAME="harbour-tech-message"
LEGACY_APP_NAME="harbour-fishmessage"
APP_TITLE="Tech-Message"
LOCAL_MODE=0
KEEP_DATA=0
REMOTE=""

# === Argument Parsing ===
# Parses CLI flags for local execution, remote SSH targets, and optional data preservation.
for arg in "$@"; do
    case "$arg" in
        --local)      LOCAL_MODE=1 ;;
        --keep-data)  KEEP_DATA=1 ;;
        --purge|-y|--yes) ;;
        -h|--help)
            sed -n '3,22p' "$0"
            exit 0
            ;;
        *)
            if [ -z "$REMOTE" ]; then
                REMOTE="$arg"
            else
                echo "Unknown argument: $arg" >&2
                exit 1
            fi
            ;;
    esac
done

# === Remote SSH Uninstallation ===
# Uploads this script to the target device and executes it remotely under root privileges.
# Remote SSH mode
if [ "$LOCAL_MODE" -eq 0 ] && [ -n "$REMOTE" ]; then
    case "$REMOTE" in
        *@*) ;;
        *)   REMOTE="defaultuser@${REMOTE}" ;;
    esac
    REMOTE_USER="${REMOTE%@*}"
    EXTRA="--local"
    [ "$KEEP_DATA" -eq 1 ] && EXTRA="$EXTRA --keep-data"

    echo "[1/3] Uploading ${APP_TITLE} uninstaller to ${REMOTE}..."
    ssh "$REMOTE" "cat > /tmp/${APP_NAME}-uninstall.sh && chmod 0755 /tmp/${APP_NAME}-uninstall.sh" < "$0"

    echo "[2/3] Running uninstaller on device..."
    if [ "$REMOTE_USER" = "root" ]; then
        ssh "$REMOTE" "sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    else
        echo "      (Enter your Sailfish OS Developer Mode password when prompted by devel-su)"
        ssh -t "$REMOTE" "devel-su sh /tmp/${APP_NAME}-uninstall.sh ${EXTRA}"
    fi

    echo "[3/3] Cleaning up temporary files..."
    ssh "$REMOTE" "rm -f /tmp/${APP_NAME}-uninstall.sh" >/dev/null 2>&1 || true
    exit 0
fi

# === Privilege Elevation & Self-Relocation ===
# Elevates via devel-su if needed and relocates the script to /tmp so /usr/share can be removed cleanly.
# Auto-elevate with devel-su on device
if [ "$(id -u)" -ne 0 ]; then
    if command -v devel-su >/dev/null 2>&1; then
        echo "Elevating with devel-su (enter your Sailfish OS Developer Mode password)..."
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec devel-su sh "$0" --local --keep-data
        else
            exec devel-su sh "$0" --local
        fi
    fi
    echo "ERROR: Please run as root (devel-su sh uninstall.sh)" >&2
    exit 1
fi

# If invoked from inside /usr/share/${APP_NAME}, re-exec from /tmp so self-removal is clean
case "$0" in
    /usr/share/${APP_NAME}/*)
        TMP_SELF="/tmp/${APP_NAME}-uninstall-$$.sh"
        cp -f "$0" "$TMP_SELF"
        chmod 0755 "$TMP_SELF"
        if [ "$KEEP_DATA" -eq 1 ]; then
            exec sh "$TMP_SELF" --local --keep-data
        else
            exec sh "$TMP_SELF" --local
        fi
        ;;
    /tmp/${APP_NAME}-uninstall-*.sh)
        trap 'rm -f "$0"' EXIT INT TERM
        ;;
esac

DEF_USER="defaultuser"
[ -d /home/defaultuser ] || DEF_USER="nemo"
DEF_HOME="/home/${DEF_USER}"

# === Process Termination & System File Removal ===
# Stops running Tech-Message processes and deletes installed binaries, icons, and legacy entries.
echo "Uninstalling ${APP_TITLE} (${APP_NAME})..."

# 1. Stop running app instances
pkill -f "sailfish-qml.*${APP_NAME}" 2>/dev/null || true
pkill -f "sailfish-qml.*${LEGACY_APP_NAME}" 2>/dev/null || true
pkill -f "/usr/share/${APP_NAME}" 2>/dev/null || true

# 2. Remove system files, desktop entries, and icons (including legacy FishMessage)
rm -rf "/usr/share/${APP_NAME}" "/usr/share/${LEGACY_APP_NAME}"
rm -f \
    "/usr/share/applications/${APP_NAME}.desktop" \
    "/usr/share/applications/${LEGACY_APP_NAME}.desktop"

for sz in 86 108 128 172; do
    rm -f "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
    rm -f "/usr/share/icons/hicolor/${sz}x${sz}/apps/${LEGACY_APP_NAME}.png"
done

# === Settings Hub & Sailjail Cleanup ===
# Unregisters the Tech-Message plugin and removes shared hub or permission files when no siblings remain.
# 3. Remove Tech-Message plugin from TechApps Settings Hub
APPS_D="/usr/share/techapps-settings/apps.d"
rm -f \
    "${APPS_D}/40-tech-message.json" \
    "${APPS_D}/TechMessageSettingsPage.qml" \
    "${APPS_D}/techmessage_settings_helper.py" \
    "${APPS_D}/__pycache__/techmessage_settings_helper"*.pyc

# Remove shared TechApps Settings Hub ONLY if no other TechApps plugins remain
if [ -d "${APPS_D}" ] && ! ls "${APPS_D}"/*.json >/dev/null 2>&1; then
    echo "No other TechApps plugins remaining — removing shared TechApps Settings Hub..."
    rm -rf /usr/share/techapps-settings
    rm -f /usr/share/jolla-settings/entries/techapps.json
    for d in icons-monochrome z1.0/icons-monochrome z1.25/icons-monochrome z1.5/icons-monochrome z1.75/icons-monochrome z2.0/icons-monochrome z2.5/icons-monochrome; do
        rm -f "/usr/share/themes/sailfish-default/silica/${d}/icon-m-techapps.png"
    done
fi

# Remove shared TechSuite Sailjail permission ONLY if no other TechSuite app remains
if [ ! -d /usr/share/harbour-tech-calendar ] && [ ! -d /usr/share/harbour-tech-web ] && [ ! -d /usr/share/harbour-tech-music ] && [ ! -d /usr/share/harbour-tech-tok ]; then
    rm -f /etc/sailjail/permissions/TechSuite.permission
fi

# === User Data Purge & Cache Refresh ===
# Removes per-user data/cache unless --keep-data is set, then refreshes desktop and icon caches.
# 4. Remove all per-user data, settings, cache, and Sailjail directories (unless --keep-data)
if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Purging all per-user ${APP_TITLE} data, settings, archives, and cache..."
    rm -rf \
        "${DEF_HOME}/.local/share/${APP_NAME}" \
        "${DEF_HOME}/.local/share/${LEGACY_APP_NAME}" \
        "${DEF_HOME}/.local/share/org.techmessage" \
        "${DEF_HOME}/.local/share/org.fishmessage" \
        "${DEF_HOME}/.config/${APP_NAME}" \
        "${DEF_HOME}/.config/${LEGACY_APP_NAME}" \
        "${DEF_HOME}/.config/org.techmessage" \
        "${DEF_HOME}/.config/org.fishmessage" \
        "${DEF_HOME}/.cache/${APP_NAME}" \
        "${DEF_HOME}/.cache/${LEGACY_APP_NAME}" \
        "${DEF_HOME}/.cache/org.techmessage" \
        "${DEF_HOME}/.cache/org.fishmessage"
else
    echo "Preserving per-user data (--keep-data)."
fi

# 5. Refresh Sailfish OS desktop & icon caches
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

if [ "$KEEP_DATA" -eq 0 ]; then
    echo "Done! ${APP_TITLE} and all of its user data/settings/cache have been completely removed."
    echo "(Native Sailfish OS system SMS/MMS history in commhistory.db was left untouched.)"
else
    echo "Done! ${APP_TITLE} system files removed (user data preserved)."
fi
