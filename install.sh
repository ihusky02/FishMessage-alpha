#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# install.sh - Install Tech-Message (harbour-tech-message) on Sailfish OS
# Immutable Tech Suite package identifier: tech.message.com.pl
#
# Usage:
#   Directly on phone:  devel-su sh install.sh   (or simply: sh install.sh)
#   From PC over SSH:   sh install.sh defaultuser@192.168.2.15
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_NAME="harbour-tech-message"
LEGACY_APP_NAME="harbour-fishmessage"

# === Remote SSH Deployment ===
# Packages the repository and runs the local installer on a target Sailfish OS device over SSH.
if [ $# -ge 1 ] && [ "$1" != "--local" ]; then
    REMOTE="$1"
    case "$REMOTE" in
        *@*) ;;
        *)   REMOTE="defaultuser@${REMOTE}" ;;
    esac

    REMOTE_USER="${REMOTE%@*}"
    CTRL_SOCK="/tmp/${APP_NAME}-ssh-$$.sock"
    SSH_OPTS="-o ControlMaster=auto -o ControlPersist=60 -o ControlPath=${CTRL_SOCK}"

    cleanup_ssh() {
        ssh -o ControlPath="${CTRL_SOCK}" -O exit "$REMOTE" >/dev/null 2>&1 || true
        rm -f "${CTRL_SOCK}" 2>/dev/null || true
    }
    trap cleanup_ssh EXIT INT TERM

    echo "[1/3] Uploading Tech-Message to ${REMOTE}..."
    COPYFILE_DISABLE=1 tar -cf - --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' --exclude='.DS_Store' --exclude='._*' -C "${APP_DIR}" . \
        | ssh ${SSH_OPTS} "$REMOTE" "rm -rf /tmp/${APP_NAME}-install && mkdir -p /tmp/${APP_NAME}-install && tar -xf - -C /tmp/${APP_NAME}-install"

    echo "[2/3] Running installer on device..."
    if [ "$REMOTE_USER" = "root" ]; then
        ssh ${SSH_OPTS} "$REMOTE" "sh /tmp/${APP_NAME}-install/install.sh --local"
    else
        echo "      (Enter your Sailfish OS Developer Mode password when prompted by devel-su)"
        ssh -t ${SSH_OPTS} "$REMOTE" "devel-su sh /tmp/${APP_NAME}-install/install.sh --local"
    fi

    echo "[3/3] Cleaning up temporary files..."
    ssh ${SSH_OPTS} "$REMOTE" "rm -rf /tmp/${APP_NAME}-install" >/dev/null 2>&1 || true
    exit 0
fi

# === Privilege Elevation ===
# Re-executes the installer with root privileges via devel-su when launched directly on the device.
if [ "$(id -u)" -ne 0 ]; then
    if command -v devel-su >/dev/null 2>&1; then
        echo "Elevating with devel-su (enter your Sailfish OS Developer Mode password)..."
        exec devel-su sh "$0" --local
    fi
    echo "ERROR: Please run as root (devel-su sh install.sh)" >&2
    exit 1
fi

# === System File & Icon Installation ===
# Copies QML, Python, Sailjail permissions, desktop entries, and app icons into /usr/share.
echo "Installing Tech-Message into /usr/share/${APP_NAME}..."
mkdir -p \
    "/usr/share/${APP_NAME}/qml/pages" \
    "/usr/share/${APP_NAME}/qml/cover" \
    "/usr/share/${APP_NAME}/python" \
    /usr/share/applications \
    /etc/sailjail/permissions

cp -a "${APP_DIR}/qml/"* "/usr/share/${APP_NAME}/qml/"
cp -a "${APP_DIR}/python/"* "/usr/share/${APP_NAME}/python/"
cp -a "${APP_DIR}/VERSION" "/usr/share/${APP_NAME}/VERSION"
if [ -f "${APP_DIR}/uninstall.sh" ]; then
    cp -a "${APP_DIR}/uninstall.sh" "/usr/share/${APP_NAME}/uninstall.sh"
fi
cp -a "${APP_DIR}/${APP_NAME}.desktop" "/usr/share/applications/${APP_NAME}.desktop"

if [ -f "${APP_DIR}/sailjail/TechSuite.permission" ]; then
    cp -a "${APP_DIR}/sailjail/TechSuite.permission" /etc/sailjail/permissions/TechSuite.permission
    chmod 0644 /etc/sailjail/permissions/TechSuite.permission
fi

for sz in 86 108 128 172; do
    if [ -f "${APP_DIR}/icons/${APP_NAME}-${sz}.png" ]; then
        mkdir -p "/usr/share/icons/hicolor/${sz}x${sz}/apps"
        cp -a "${APP_DIR}/icons/${APP_NAME}-${sz}.png" \
              "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
        chmod 0644 "/usr/share/icons/hicolor/${sz}x${sz}/apps/${APP_NAME}.png"
    fi
done

find "/usr/share/${APP_NAME}" -type d -exec chmod 0755 {} +
find "/usr/share/${APP_NAME}" -type f -exec chmod 0644 {} +
[ -f "/usr/share/${APP_NAME}/uninstall.sh" ] && chmod 0755 "/usr/share/${APP_NAME}/uninstall.sh"
chown -R root:root "/usr/share/${APP_NAME}"
chmod 0644 "/usr/share/applications/${APP_NAME}.desktop"
chown root:root "/usr/share/applications/${APP_NAME}.desktop"

# === Runtime Dependencies & Legacy Migration ===
# Ensures QML/PyOtherSide packages exist, removes legacy FishMessage launcher files, and registers Settings.
# Ensure required lightweight runtime packages exist
if ! command -v sailfish-qml >/dev/null 2>&1; then
    pkcon -y install libsailfishapp-launcher pyotherside-qml-plugin-python3-qt5 2>/dev/null \
        || zypper --non-interactive install libsailfishapp-launcher pyotherside-qml-plugin-python3-qt5 || true
fi

# Migrate legacy harbour-fishmessage installation cleanly if present
if [ -f "/usr/share/applications/${LEGACY_APP_NAME}.desktop" ]; then
    rm -f "/usr/share/applications/${LEGACY_APP_NAME}.desktop"
fi
for sz in 86 108 128 172; do
    rm -f "/usr/share/icons/hicolor/${sz}x${sz}/apps/${LEGACY_APP_NAME}.png"
done

# Install/update shared Sailfish OS Settings > System > TechApps hub and register Tech-Message plugin
if [ -f "${APP_DIR}/techapps-settings/install-techapps-hub.sh" ]; then
    sh "${APP_DIR}/techapps-settings/install-techapps-hub.sh" "${APP_DIR}/techapps-settings"
fi

# Refresh desktop & icon cache
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true

# === User Data Migration & Cache Cleanup ===
# Copies legacy user data on first upgrade and clears stale runtime overrides before finishing.
# Preserve existing user data when migrating from legacy harbour-fishmessage
DEF_USER="defaultuser"
[ -d /home/defaultuser ] || DEF_USER="nemo"
LEGACY_DATA="/home/${DEF_USER}/.local/share/${LEGACY_APP_NAME}"
NEW_DATA="/home/${DEF_USER}/.local/share/${APP_NAME}"
if [ -d "$LEGACY_DATA" ] && [ ! -d "$NEW_DATA" ]; then
    cp -a "$LEGACY_DATA" "$NEW_DATA"
    rm -rf "${NEW_DATA}/runtime"
fi

# Clear any older user-runtime override if installing a newer system version
USER_RT="${NEW_DATA}/runtime"
if [ -d "$USER_RT" ]; then
    rm -rf "$USER_RT"
fi

echo "Done! Launch Tech-Message from the Sailfish OS App Grid."
