// SecureGroupChatPage.qml - End-to-end encrypted group chat view supporting FMG1 envelopes over SMS or local copy.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: sgChatPage

    // === Group State & Encryption Actions ===
    // Loads decrypted group history, encrypts outgoing FMG1 messages, and ingests pasted envelopes.
    property string groupId: ""
    property string groupName: ""
    property var groupInfo: ({})
    property var messages: []
    property bool showDecryptPanel: false
    property string bannerText: ""

    RemorsePopup {
        id: remorse
    }

    Timer {
        id: bannerTimer
        interval: 3800
        onTriggered: sgChatPage.bannerText = ""
    }

    function showToast(msg) {
        bannerText = msg
        bannerTimer.restart()
    }

    function reloadChat() {
        if (!groupId) return
        appWindow.callBackend("get_secure_group_detail", [groupId], function(res) {
            if (res && res.ok) {
                sgChatPage.groupInfo = res.group || {}
                sgChatPage.groupName = (res.group && res.group.name) ? res.group.name : sgChatPage.groupName
                sgChatPage.messages = res.messages || []
                scrollBottomTimer.restart()
            }
        })
    }

    Timer {
        id: scrollBottomTimer
        interval: 50
        repeat: false
        onTriggered: msgList.positionViewAtEnd()
    }

    function sendEncrypted() {
        var txt = msgInput.text.trim()
        if (txt.length === 0 || !groupId) return
        appWindow.callBackend("encrypt_secure_group_message", [groupId, txt], function(res) {
            if (!res || !res.ok) {
                showToast((res && res.error) ? res.error : appWindow.tr("sg_err_encrypt"))
                return
            }
            msgInput.text = ""
            reloadChat()
            appWindow.secureGroupsChanged()

            var env = res.envelope || ""
            var recips = res.recipients || []
            if (res.transportMode === "sms" && recips.length > 0 && env.length > 0) {
                var sentCount = 0
                var luid = appWindow.defaultLocalUid()
                for (var i = 0; i < recips.length; i++) {
                    if (appWindow.sendSms(luid, recips[i], env, -1)) {
                        sentCount++
                    }
                }
                showToast(appWindow.trFmt("sg_sent_sms_toast", { count: sentCount, epoch: res.epoch || 1 }))
            } else {
                Clipboard.text = env
                showToast(appWindow.trFmt("sg_encrypted_local_toast", { epoch: res.epoch || 1 }))
            }
        })
    }

    function decryptPasted() {
        var raw = decryptInput.text.trim()
        if (raw.length === 0) return
        appWindow.callBackend("ingest_secure_group_envelope", [raw, appWindow.tr("contact")], function(res) {
            if (res && res.ok) {
                decryptInput.text = ""
                showDecryptPanel = false
                reloadChat()
                appWindow.secureGroupsChanged()
                showToast(res.duplicate ? appWindow.tr("sg_decrypt_dup") : appWindow.tr("sg_decrypt_ok"))
            } else {
                showToast((res && res.error) ? res.error : appWindow.tr("sg_decrypt_fail"))
            }
        })
    }

    Connections {
        target: appWindow
        onSecureGroupsChanged: sgChatPage.reloadChat()
    }

    Component.onCompleted: reloadChat()

    // === Encrypted Message Stream & Group Menu ===
    // Lists decrypted bubbles with epoch badges and provides key rotation, invite export, and transport toggles.
    SilicaListView {
        id: msgList
        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            bottom: composerCol.top
        }
        clip: true
        spacing: Theme.paddingSmall
        model: sgChatPage.messages

        PullDownMenu {
            MenuItem {
                text: appWindow.tr("sg_delete_group")
                onClicked: {
                    remorse.execute(appWindow.tr("sg_deleting_group"), function() {
                        appWindow.callBackend("delete_secure_group", [sgChatPage.groupId], function() {
                            appWindow.secureGroupsChanged()
                            pageStack.pop()
                        })
                    })
                }
            }
            MenuItem {
                text: (sgChatPage.groupInfo.transportMode === "local")
                      ? appWindow.tr("sg_switch_to_sms")
                      : appWindow.tr("sg_switch_to_local")
                onClicked: {
                    var nextMode = (sgChatPage.groupInfo.transportMode === "local") ? "sms" : "local"
                    appWindow.callBackend("set_secure_group_transport", [sgChatPage.groupId, nextMode], function(res) {
                        if (res && res.ok) {
                            sgChatPage.groupInfo = res.group
                            showToast(nextMode === "sms" ? appWindow.tr("sg_transport_sms") : appWindow.tr("sg_transport_local"))
                        }
                    })
                }
            }
            MenuItem {
                text: appWindow.tr("sg_rotate_key")
                onClicked: {
                    appWindow.callBackend("rotate_secure_group_key", [sgChatPage.groupId], function(res) {
                        if (res && res.ok && res.group) {
                            sgChatPage.groupInfo = res.group
                            appWindow.secureGroupsChanged()
                            showToast(appWindow.trFmt("sg_rotated_toast", { epoch: res.group.epoch, fp: res.group.fingerprint }))
                        }
                    })
                }
            }
            MenuItem {
                text: sgChatPage.showDecryptPanel ? appWindow.tr("sg_hide_decrypt") : appWindow.tr("sg_paste_decrypt")
                onClicked: sgChatPage.showDecryptPanel = !sgChatPage.showDecryptPanel
            }
            MenuItem {
                text: appWindow.tr("sg_copy_invite")
                onClicked: {
                    appWindow.callBackend("export_secure_group_invite", [sgChatPage.groupId], function(res) {
                        if (res && res.ok) {
                            Clipboard.text = res.invite
                            showToast(appWindow.trFmt("sg_invite_copied", { fp: res.fingerprint }))
                        }
                    })
                }
            }
        }

        header: Column {
            width: msgList.width
            spacing: Theme.paddingSmall

            PageHeader {
                title: "🔒 " + (sgChatPage.groupName || sgChatPage.groupId)
                description: sgChatPage.bannerText.length > 0
                             ? sgChatPage.bannerText
                             : ("E" + (sgChatPage.groupInfo.epoch || 1)
                                + " • " + (sgChatPage.groupInfo.fingerprint || "")
                                + " • " + (sgChatPage.groupInfo.transportMode === "local" ? "LOCAL" : "SMS E2EE"))
            }

            Column {
                visible: sgChatPage.showDecryptPanel
                width: parent.width
                spacing: Theme.paddingSmall

                TextArea {
                    id: decryptInput
                    width: parent.width
                    placeholderText: "FMG1:..."
                    label: appWindow.tr("sg_paste_decrypt")
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    enabled: decryptInput.text.trim().length > 10
                    text: appWindow.tr("sg_decrypt_btn")
                    onClicked: sgChatPage.decryptPasted()
                }
            }
        }

        ViewPlaceholder {
            enabled: msgList.count === 0 && !sgChatPage.showDecryptPanel
            text: appWindow.tr("sg_chat_empty")
            hintText: appWindow.tr("sg_chat_empty_hint")
        }

        delegate: Item {
            width: msgList.width
            height: bubbleRect.height + Theme.paddingSmall
            property bool isMine: modelData.direction === "sent"

            Rectangle {
                id: bubbleRect
                width: Math.min(msgList.width * 0.84, Math.max(Theme.itemSizeExtraLarge * 1.4, bubbleCol.implicitWidth + Theme.paddingLarge * 1.6))
                height: bubbleCol.implicitHeight + Theme.paddingMedium * 1.4
                anchors.right: isMine ? parent.right : undefined
                anchors.left: isMine ? undefined : parent.left
                anchors.rightMargin: Theme.horizontalPageMargin
                anchors.leftMargin: Theme.horizontalPageMargin
                radius: Theme.paddingMedium
                color: isMine
                       ? Theme.rgba(Theme.highlightBackgroundColor, 0.30)
                       : Theme.rgba("#1de9b6", 0.14)
                border.width: 1
                border.color: isMine
                              ? Theme.rgba(Theme.highlightColor, 0.45)
                              : Theme.rgba("#1de9b6", 0.45)

                Column {
                    id: bubbleCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        leftMargin: Theme.paddingMedium
                        rightMargin: Theme.paddingMedium
                    }
                    spacing: 2

                    Label {
                        width: parent.width
                        text: (isMine ? appWindow.tr("you") : (modelData.sender || appWindow.tr("contact")))
                              + " • 🔒 E" + (modelData.epoch || 1)
                              + " • " + (modelData.timeStr || "")
                        font.pixelSize: Theme.fontSizeTiny
                        color: "#1de9b6"
                    }

                    Label {
                        width: parent.width
                        text: modelData.text || ""
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.primaryColor
                        wrapMode: Text.Wrap
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }

    // === Encrypted Message Composer ===
    // Captures plaintext input and triggers AES-256-GCM encryption and dispatch on send.
    Rectangle {
        id: composerCol
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }
        height: Math.max(Theme.itemSizeMedium, msgInput.height + Theme.paddingSmall)
        color: Theme.rgba(Theme.overlayBackgroundColor, 0.28)

        Row {
            anchors {
                left: parent.left
                right: parent.right
                verticalCenter: parent.verticalCenter
                leftMargin: Theme.paddingSmall
                rightMargin: Theme.paddingSmall
            }

            TextArea {
                id: msgInput
                width: parent.width - sendEncBtn.width
                placeholderText: appWindow.tr("sg_write_placeholder")
                labelVisible: false
                height: Math.min(Theme.itemSizeLarge * 2.2, Math.max(Theme.itemSizeSmall, implicitHeight))
            }

            IconButton {
                id: sendEncBtn
                anchors.verticalCenter: parent.verticalCenter
                enabled: msgInput.text.trim().length > 0
                icon.source: "image://theme/icon-m-send"
                onClicked: sgChatPage.sendEncrypted()
            }
        }
    }
}
