// NewMessagePage.qml - Compose page for starting new SMS or MMS threads with live contact filtering.
import QtQuick 2.0
import Sailfish.Silica 1.0
import org.nemomobile.contacts 1.0

Page {
    id: newMsgPage

    // === Attachment State & Contact Search ===
    // Tracks pending MMS attachments and filters system phone contacts as the recipient input changes.
    property string attachedPath: ""
    property string attachedName: ""
    property string attachedSizeText: ""
    property bool attachedIsImage: false
    property bool showAttachChoices: false
    property string errorText: ""

    PeopleModel {
        id: contactsModel
        requiredProperty: PeopleModel.PhoneNumberRequired
        filterPattern: recipientField.text
    }

    // === Attachment Picking & Message Dispatch ===
    // Validates picked files through the backend and dispatches either an SMS or MMS to the recipient.
    function clearAttachment() {
        attachedPath = ""
        attachedName = ""
        attachedSizeText = ""
        attachedIsImage = false
    }

    function setAttachmentFromUrl(urlStr) {
        showAttachChoices = false
        if (!urlStr || String(urlStr).length === 0) return
        appWindow.callBackend("inspect_attachment", [String(urlStr)], function(info) {
            if (info && info.ok) {
                attachedPath = info.path
                attachedName = info.name
                attachedSizeText = info.sizeText
                attachedIsImage = !!info.isImage
                errorText = ""
            } else {
                errorText = appWindow.formatAttachmentError(info)
            }
        })
    }

    function openImagePicker() {
        showAttachChoices = false
        var picker = pageStack.push(appWindow.pageUrl("pages/SafeImagePickerPage.qml"))
        if (picker) {
            picker.fileSelected.connect(function(path) {
                newMsgPage.setAttachmentFromUrl(path)
            })
        }
    }

    function openFilePicker() {
        showAttachChoices = false
        var picker = pageStack.push(appWindow.pageUrl("pages/SafeFilePickerPage.qml"))
        if (picker) {
            picker.fileSelected.connect(function(path) {
                newMsgPage.setAttachmentFromUrl(path)
            })
        }
    }

    function sendMessage() {
        var recipient = appWindow.normalizePhoneNumber(recipientField.text)
        var txt = bodyInput.text
        var hasAtt = attachedPath.length > 0
        if (recipient.length === 0) {
            errorText = appWindow.tr("err_enter_recipient")
            return
        }
        if (!hasAtt && txt.trim().length === 0) {
            errorText = appWindow.tr("err_enter_message")
            return
        }
        errorText = ""
        var ok = hasAtt
                 ? appWindow.sendMms([recipient], attachedPath, txt)
                 : appWindow.sendSms(appWindow.defaultLocalUid(), recipient, txt, -1)
        if (ok) {
            pageStack.pop()
        } else {
            errorText = hasAtt ? appWindow.tr("mms_send_failed") : appWindow.tr("sms_send_failed")
        }
    }

    // === Recipient Input & Filtered Contact List ===
    // Displays the phone number/search field, validation errors, and clickable contact matches.
    PageHeader {
        id: hdr
        title: appWindow.tr("new_message")
    }

    Column {
        id: topArea
        anchors {
            top: hdr.bottom
            left: parent.left
            right: parent.right
        }

        TextField {
            id: recipientField
            width: parent.width
            label: appWindow.tr("recipient_label")
            placeholderText: appWindow.tr("recipient_placeholder")
            EnterKey.iconSource: "image://theme/icon-m-enter-next"
            EnterKey.onClicked: bodyInput.forceActiveFocus()
        }

        Label {
            visible: newMsgPage.errorText.length > 0
            x: Theme.horizontalPageMargin
            width: parent.width - Theme.horizontalPageMargin * 2
            text: newMsgPage.errorText
            font.pixelSize: Theme.fontSizeExtraSmall
            color: Theme.errorColor
            wrapMode: Text.Wrap
        }
    }

    SilicaListView {
        id: contactList
        anchors {
            top: topArea.bottom
            left: parent.left
            right: parent.right
            bottom: composerDock.top
        }
        clip: true
        cacheBuffer: 200
        model: contactsModel

        PullDownMenu {
            MenuItem {
                text: appWindow.tr("bulk_sms_switch")
                onClicked: {
                    var initRecips = []
                    var cur = appWindow.normalizePhoneNumber(recipientField.text)
                    if (cur.length > 0) {
                        initRecips.push({ "name": cur, "phone": cur })
                    }
                    pageStack.replace(appWindow.pageUrl("pages/BulkSmsPage.qml"), {
                        "initialRecipients": initRecips,
                        "initialBody": bodyInput.text
                    })
                }
            }
        }

        delegate: BackgroundItem {
            width: contactList.width
            height: Theme.itemSizeSmall
            property string phoneNum: (model.person && model.person.phoneDetails && model.person.phoneDetails.length > 0)
                                      ? model.person.phoneDetails[0].number
                                      : ""
            visible: phoneNum.length > 0
            onClicked: {
                recipientField.text = appWindow.normalizePhoneNumber(phoneNum)
                bodyInput.forceActiveFocus()
            }

            Column {
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }

                Label {
                    width: parent.width
                    text: model.displayLabel || phoneNum
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.primaryColor
                    truncationMode: TruncationMode.Fade
                }
                Label {
                    width: parent.width
                    text: phoneNum
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryColor
                }
            }
        }
    }

    // === Bottom Composer & Attachment Dock ===
    // Hosts attachment type choices, the active file preview chip, and the message input bar.
    Column {
        id: composerDock
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }

        Rectangle {
            visible: newMsgPage.showAttachChoices
            width: parent.width
            height: attachRow.height + Theme.paddingMedium
            color: Theme.rgba(Theme.highlightDimmerColor, 0.96)

            Row {
                id: attachRow
                anchors.centerIn: parent
                spacing: Theme.paddingMedium

                Button {
                    text: appWindow.tr("photo_image")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: newMsgPage.openImagePicker()
                }
                Button {
                    text: appWindow.tr("any_file")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: newMsgPage.openFilePicker()
                }
            }
        }

        Rectangle {
            visible: newMsgPage.attachedPath.length > 0
            width: parent.width
            height: Theme.itemSizeSmall
            color: Theme.rgba(Theme.highlightBackgroundColor, 0.18)

            Row {
                anchors {
                    fill: parent
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.paddingSmall
                }
                spacing: Theme.paddingMedium

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - clearBtn.width - Theme.paddingMedium
                    text: "📎 " + newMsgPage.attachedName + " (" + newMsgPage.attachedSizeText + ")"
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.highlightColor
                    truncationMode: TruncationMode.Fade
                }

                IconButton {
                    id: clearBtn
                    anchors.verticalCenter: parent.verticalCenter
                    icon.source: "image://theme/icon-m-clear"
                    onClicked: newMsgPage.clearAttachment()
                }
            }
        }

        Rectangle {
            width: parent.width
            height: Math.max(Theme.itemSizeMedium, bodyInput.height + Theme.paddingSmall)
            color: Theme.rgba(Theme.overlayBackgroundColor, 0.25)

            Row {
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.paddingSmall
                    rightMargin: Theme.paddingSmall
                }

                IconButton {
                    id: paperclipBtn
                    anchors.verticalCenter: parent.verticalCenter
                    icon.source: "image://theme/icon-m-attach"
                    highlighted: down || newMsgPage.showAttachChoices || newMsgPage.attachedPath.length > 0
                    onClicked: newMsgPage.showAttachChoices = !newMsgPage.showAttachChoices
                }

                TextArea {
                    id: bodyInput
                    width: parent.width - paperclipBtn.width - sendNewBtn.width
                    placeholderText: newMsgPage.attachedPath.length > 0
                                     ? appWindow.tr("add_mms_caption")
                                     : appWindow.tr("write_sms_placeholder")
                    labelVisible: false
                    height: Math.min(Theme.itemSizeLarge * 2.2, Math.max(Theme.itemSizeSmall, implicitHeight))
                }

                IconButton {
                    id: sendNewBtn
                    anchors.verticalCenter: parent.verticalCenter
                    enabled: recipientField.text.trim().length > 0 && (bodyInput.text.trim().length > 0 || newMsgPage.attachedPath.length > 0)
                    icon.source: "image://theme/icon-m-send"
                    onClicked: newMsgPage.sendMessage()
                }
            }
        }
    }
}
