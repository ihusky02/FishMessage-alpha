// UpdatePage.qml - App information, release channel selector, and GitHub self-update page.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: updatePage

    // === Release Channel State ===
    // Queries and synchronizes the active Stable/Alpha update channel from the Python backend.
    property string activeChannel: "stable"
    property string activeRepo: "ihusky02/FishMessage"

    function refreshChannel() {
        appWindow.callBackend("get_update_channel", [], function(res) {
            if (res && res.channel) {
                updatePage.activeChannel = res.channel
                updatePage.activeRepo = res.repo || "ihusky02/FishMessage"
                channelCombo.currentIndex = (res.channel === "alpha") ? 1 : 0
            }
        })
    }

    Component.onCompleted: refreshChannel()

    // === Version Metadata & Update Controls ===
    // Displays app details, channel selector, update progress, release notes, and privacy summary.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge

        VerticalScrollDecorator {}

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("updates_and_about")
            }

            SectionHeader {
                text: "Tech-Message"
            }

            DetailItem {
                label: appWindow.tr("installed_version")
                value: "v" + appWindow.appVersion
            }

            DetailItem {
                label: appWindow.tr("github_repo")
                value: updatePage.activeRepo
            }

            ComboBox {
                id: channelCombo
                label: "Channel"
                currentIndex: updatePage.activeChannel === "alpha" ? 1 : 0
                menu: ContextMenu {
                    MenuItem {
                        text: "Stable (ihusky02/FishMessage)"
                        onClicked: {
                            appWindow.callBackend("set_update_channel", ["stable"], function(res) {
                                if (res) {
                                    updatePage.activeChannel = res.channel
                                    updatePage.activeRepo = res.repo
                                }
                            })
                        }
                    }
                    MenuItem {
                        text: "Alpha (ihusky02/FishMessage-alpha)"
                        onClicked: {
                            appWindow.callBackend("set_update_channel", ["alpha"], function(res) {
                                if (res) {
                                    updatePage.activeChannel = res.channel
                                    updatePage.activeRepo = res.repo
                                }
                            })
                        }
                    }
                }
            }

            DetailItem {
                label: appWindow.tr("license")
                value: "GPL-3.0-or-later"
            }

            SectionHeader {
                text: appWindow.tr("github_auto_update")
            }

            Row {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                spacing: Theme.paddingMedium

                BusyIndicator {
                    size: BusyIndicatorSize.ExtraSmall
                    running: appWindow.updateChecking || appWindow.updateInstalling
                    visible: running
                    anchors.verticalCenter: parent.verticalCenter
                }

                Label {
                    width: parent.width - ((appWindow.updateChecking || appWindow.updateInstalling) ? Theme.iconSizeExtraSmall + Theme.paddingMedium : 0)
                    wrapMode: Text.Wrap
                    font.pixelSize: Theme.fontSizeSmall
                    color: appWindow.updateAvailable || appWindow.updateInstalledNeedsRestart
                           ? Theme.highlightColor
                           : Theme.secondaryColor
                    text: appWindow.updateStatusText.length > 0
                          ? appWindow.updateStatusText
                          : appWindow.tr("update_tap_hint")
                }
            }

            Label {
                visible: appWindow.latestNotes.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                wrapMode: Text.Wrap
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                text: appWindow.latestNotes
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !appWindow.updateChecking && !appWindow.updateInstalling
                text: appWindow.tr("check_for_updates")
                onClicked: appWindow.checkForUpdates(true)
            }

            Button {
                visible: appWindow.updateAvailable && appWindow.latestDownloadUrl.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !appWindow.updateInstalling
                text: appWindow.trFmt("download_and_install", { ver: appWindow.latestVersion })
                onClicked: appWindow.installLatestUpdate()
            }

            SectionHeader {
                text: appWindow.tr("memory_and_privacy")
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                wrapMode: Text.Wrap
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                text: appWindow.tr("memory_privacy_desc")
            }
        }
    }
}
