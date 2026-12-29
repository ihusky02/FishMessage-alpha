// SPDX-License-Identifier: GPL-3.0-or-later
// TechMessageSettingsPage.qml - Drop-in Tech-Message settings page for Sailfish OS Settings > TechApps
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5

Page {
    id: page

    allowedOrientations: Orientation.All
    property string uiLang: Qt.locale().name.slice(0, 2).toLowerCase()
    property var cfg: ({
        "version": "0.1.0",
        "updateChannel": "stable"
    })

    // === Localization & Settings Bridge ===
    // Synchronizes UI controls with the Python helper and persists settings patches on change.
    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function syncControls() {
        chCombo.currentIndex = cfg.updateChannel === "alpha" ? 1 : 0
    }

    function savePatch(patch) {
        py.call("techmessage_settings_helper.save_settings", [patch], function(res) {
            if (res) {
                page.cfg = res
                page.syncControls()
            }
        })
    }

    Python {
        id: py
        Component.onCompleted: {
            addImportPath("/usr/share/techapps-settings/apps.d")
            importModule("techmessage_settings_helper", function() {
                py.call("techmessage_settings_helper.get_settings", [], function(res) {
                    if (res) {
                        page.cfg = res
                        page.syncControls()
                    }
                })
            })
        }
    }

    // === Settings Page Controls ===
    // Displays the Tech-Message header and release channel selector inside Sailfish OS Settings.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingSmall

            PageHeader {
                title: "Tech-Message"
                description: "v" + cfg.version
            }

            SectionHeader {
                text: page.t("Aktualizacje", "Updates")
            }

            ComboBox {
                id: chCombo
                label: page.t("Kanał aktualizacji", "Update Channel")
                menu: ContextMenu {
                    MenuItem { text: "Stable"; onClicked: page.savePatch({ "updateChannel": "stable" }) }
                    MenuItem { text: "Alpha";  onClicked: page.savePatch({ "updateChannel": "alpha" }) }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
