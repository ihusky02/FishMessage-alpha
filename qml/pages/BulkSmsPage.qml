// BulkSmsPage.qml - Send the same SMS individually (1-to-1) to multiple selected recipients without creating any group.
import QtQuick 2.0
import Sailfish.Silica 1.0
import org.nemomobile.contacts 1.0

Page {
    id: bulkPage

    property var initialRecipients: []
    property string initialBody: ""

    // Selected recipients list [{ name, phone, key }] and O(1) lookup map { key: true }
    property var selectedRecipients: []
    property var selectedMap: ({})
    property string errorText: ""

    PeopleModel {
        id: contactsModel
        requiredProperty: PeopleModel.PhoneNumberRequired
        filterPattern: recipientInput.text
    }

    Component.onCompleted: {
        if (initialRecipients && initialRecipients.length > 0) {
            for (var i = 0; i < initialRecipients.length; i++) {
                var item = initialRecipients[i]
                if (item && item.phone) {
                    addRecipient(item.name || item.phone, item.phone, false)
                }
            }
        }
        if (initialBody && initialBody.length > 0) {
            bodyInput.text = initialBody
        }
    }

    function _phoneKey(raw) {
        return appWindow._normalizePhone(appWindow.normalizePhoneNumber(raw))
    }

    function _rebuildMap(list) {
        var m = {}
        for (var i = 0; i < list.length; i++) {
            m[list[i].key] = true
        }
        selectedMap = m
    }

    function addRecipient(name, rawPhone, clearInput) {
        var clean = appWindow.normalizePhoneNumber(rawPhone)
        var key = _phoneKey(clean)
        if (clean.length === 0 || key.length === 0) return false
        if (selectedMap[key]) {
            if (clearInput) recipientInput.text = ""
            return false
        }
        var next = selectedRecipients.slice()
        next.push({
            "name": (name && String(name).trim().length > 0) ? String(name).trim() : clean,
            "phone": clean,
            "key": key
        })
        selectedRecipients = next
        _rebuildMap(next)
        errorText = ""
        if (clearInput) recipientInput.text = ""
        return true
    }

    function removeRecipientAt(idx) {
        if (idx < 0 || idx >= selectedRecipients.length) return
        var next = selectedRecipients.slice()
        next.splice(idx, 1)
        selectedRecipients = next
        _rebuildMap(next)
    }

    function toggleContact(name, rawPhone) {
        var clean = appWindow.normalizePhoneNumber(rawPhone)
        var key = _phoneKey(clean)
        if (clean.length === 0 || key.length === 0) return
        if (selectedMap[key]) {
            var next = []
            for (var i = 0; i < selectedRecipients.length; i++) {
                if (selectedRecipients[i].key !== key) next.push(selectedRecipients[i])
            }
            selectedRecipients = next
            _rebuildMap(next)
        } else {
            addRecipient(name, clean, true)
        }
    }

    function clearAllRecipients() {
        selectedRecipients = []
        selectedMap = ({})
    }

    function addManualInput() {
        var raw = recipientInput.text.trim()
        if (raw.length === 0) return false
        var norm = appWindow.normalizePhoneNumber(raw)
        if (/^[\+\d]+$/.test(norm) && norm.replace(/[^\d]/g, "").length >= 3) {
            addRecipient(norm, norm, true)
            return true
        }
        // If user typed a contact name and pressed Enter with a single match, select that contact
        if (contactList.count === 1) {
            try {
                var p = contactsModel.personByRow(0)
                if (p && p.phoneDetails && p.phoneDetails.length > 0 && p.phoneDetails[0].number) {
                    addRecipient(p.displayLabel || p.phoneDetails[0].number, p.phoneDetails[0].number, true)
                    return true
                }
            } catch (e) {}
            var firstItem = contactList.itemAt(10, contactList.contentY + 10)
            if (firstItem && firstItem.phoneNum && firstItem.phoneNum.length > 0) {
                addRecipient(firstItem.contactName, firstItem.phoneNum, true)
                return true
            }
        }
        errorText = appWindow.tr("bulk_sms_err_invalid_number")
        return false
    }

    // Lightweight GSM-7 vs UCS-2 SMS segment counter (no allocations beyond simple char scan)
    function smsCounterText(txt, recCount) {
        var s = String(txt || "")
        if (s.length === 0) return ""
        var isUnicode = false
        for (var i = 0; i < s.length; i++) {
            var code = s.charCodeAt(i)
            if (code > 127) {
                isUnicode = true
                break
            }
        }
        var singleMax = isUnicode ? 70 : 160
        var multiMax = isUnicode ? 67 : 153
        var segments = s.length <= singleMax ? 1 : Math.ceil(s.length / multiMax)
        var base = s.length + "/" + (segments === 1 ? singleMax : (segments * multiMax)) + " (" + segments + " SMS)"
        if (recCount > 1) {
            return base + " × " + recCount
        }
        return base
    }

    function sendAll() {
        // Include a manually typed phone number if user tapped Send directly without pressing +
        var rawPending = recipientInput.text.trim()
        if (rawPending.length > 0) {
            var pendingNorm = appWindow.normalizePhoneNumber(rawPending)
            if (/^[\+\d]+$/.test(pendingNorm) && pendingNorm.replace(/[^\d]/g, "").length >= 3) {
                addRecipient(pendingNorm, pendingNorm, true)
            }
        }

        if (selectedRecipients.length === 0) {
            errorText = appWindow.tr("bulk_sms_err_no_recipients")
            return
        }
        var txt = bodyInput.text.trim()
        if (txt.length === 0) {
            errorText = appWindow.tr("err_enter_message")
            return
        }

        var phones = []
        for (var i = 0; i < selectedRecipients.length; i++) {
            phones.push(selectedRecipients[i].phone)
        }
        errorText = ""
        var queued = appWindow.sendBulkSms(phones, txt)
        if (queued > 0) {
            pageStack.pop()
        } else {
            errorText = appWindow.tr("sms_send_failed")
        }
    }

    PageHeader {
        id: hdr
        title: appWindow.tr("bulk_sms_title")
        description: bulkPage.selectedRecipients.length > 0
                     ? appWindow.trFmt("bulk_sms_selected_count", { count: bulkPage.selectedRecipients.length })
                     : appWindow.tr("bulk_sms_subtitle")
    }

    Column {
        id: topArea
        anchors {
            top: hdr.bottom
            left: parent.left
            right: parent.right
        }
        spacing: Theme.paddingSmall

        Row {
            width: parent.width

            TextField {
                id: recipientInput
                width: parent.width - addManualBtn.width
                label: appWindow.tr("bulk_sms_add_label")
                placeholderText: appWindow.tr("recipient_placeholder")
                EnterKey.iconSource: "image://theme/icon-m-add"
                EnterKey.onClicked: bulkPage.addManualInput()
            }

            IconButton {
                id: addManualBtn
                anchors.verticalCenter: recipientInput.verticalCenter
                icon.source: "image://theme/icon-m-add"
                enabled: recipientInput.text.trim().length >= 3
                onClicked: bulkPage.addManualInput()
            }
        }

        // Compact scrollable chips area for chosen recipients (bounded height so contacts stay accessible)
        Flickable {
            id: chipsFlick
            visible: bulkPage.selectedRecipients.length > 0
            x: Theme.horizontalPageMargin
            width: parent.width - Theme.horizontalPageMargin * 2
            height: visible ? Math.min(Theme.itemSizeLarge * 2.1, chipsFlow.implicitHeight + Theme.paddingSmall) : 0
            contentWidth: width
            contentHeight: chipsFlow.implicitHeight + Theme.paddingSmall
            clip: true

            Flow {
                id: chipsFlow
                width: chipsFlick.width
                spacing: Theme.paddingSmall

                Repeater {
                    model: bulkPage.selectedRecipients

                    delegate: Rectangle {
                        height: Theme.fontSizeSmall + Theme.paddingMedium * 1.4
                        width: Math.min(chipsFlow.width, chipRow.implicitWidth + Theme.paddingMedium * 1.6)
                        radius: height / 2
                        color: Theme.rgba(Theme.highlightBackgroundColor, 0.28)
                        border.color: Theme.rgba(Theme.highlightColor, 0.65)
                        border.width: 1

                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: Theme.paddingSmall

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, chipsFlow.width - Theme.paddingLarge * 3)
                                text: modelData.name
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.primaryColor
                                truncationMode: TruncationMode.Fade
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "✕"
                                font.pixelSize: Theme.fontSizeExtraSmall
                                font.bold: true
                                color: Theme.highlightColor
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: bulkPage.removeRecipientAt(index)
                        }
                    }
                }
            }
        }

        Label {
            visible: bulkPage.errorText.length > 0
            x: Theme.horizontalPageMargin
            width: parent.width - Theme.horizontalPageMargin * 2
            text: bulkPage.errorText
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
            visible: bulkPage.selectedRecipients.length > 0
            MenuItem {
                text: appWindow.tr("bulk_sms_clear_all")
                onClicked: bulkPage.clearAllRecipients()
            }
        }

        delegate: BackgroundItem {
            id: contactRow
            width: contactList.width
            height: Theme.itemSizeSmall
            property string phoneNum: (model.person && model.person.phoneDetails && model.person.phoneDetails.length > 0)
                                      ? model.person.phoneDetails[0].number
                                      : ""
            property string contactName: model.displayLabel || phoneNum
            property string phoneKey: appWindow._normalizePhone(appWindow.normalizePhoneNumber(phoneNum))
            property bool isPicked: phoneKey.length > 0 && !!bulkPage.selectedMap[phoneKey]

            visible: phoneNum.length > 0
            highlighted: down || isPicked

            onClicked: bulkPage.toggleContact(contactName, phoneNum)

            Column {
                anchors {
                    left: parent.left
                    right: checkBadge.left
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.paddingMedium
                }

                Label {
                    width: parent.width
                    text: contactRow.contactName
                    font.pixelSize: Theme.fontSizeSmall
                    color: contactRow.isPicked ? Theme.highlightColor : Theme.primaryColor
                    font.bold: contactRow.isPicked
                    truncationMode: TruncationMode.Fade
                }
                Label {
                    width: parent.width
                    text: contactRow.phoneNum
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryColor
                }
            }

            Label {
                id: checkBadge
                anchors {
                    right: parent.right
                    rightMargin: Theme.horizontalPageMargin
                    verticalCenter: parent.verticalCenter
                }
                text: contactRow.isPicked ? "✓" : "+"
                font.pixelSize: Theme.fontSizeMedium
                font.bold: true
                color: contactRow.isPicked ? Theme.highlightColor : Theme.secondaryColor
            }
        }

        VerticalScrollDecorator {}
    }

    // === Bottom Composer Dock ===
    // Shows optional SMS segment counter and dispatches individual 1-to-1 SMS to every chosen recipient.
    Column {
        id: composerDock
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }

        Rectangle {
            visible: bodyInput.text.length > 0
            width: parent.width
            height: counterLbl.implicitHeight + Theme.paddingSmall
            color: Theme.rgba(Theme.overlayBackgroundColor, 0.35)

            Label {
                id: counterLbl
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }
                text: bulkPage.smsCounterText(bodyInput.text, bulkPage.selectedRecipients.length)
                font.pixelSize: Theme.fontSizeTiny
                color: Theme.secondaryHighlightColor
                horizontalAlignment: Text.AlignRight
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

                TextArea {
                    id: bodyInput
                    width: parent.width - sendBulkBtn.width
                    placeholderText: appWindow.tr("bulk_sms_write_placeholder")
                    labelVisible: false
                    height: Math.min(Theme.itemSizeLarge * 2.2, Math.max(Theme.itemSizeSmall, implicitHeight))
                }

                IconButton {
                    id: sendBulkBtn
                    anchors.verticalCenter: parent.verticalCenter
                    enabled: (bulkPage.selectedRecipients.length > 0 || recipientInput.text.trim().length >= 3)
                             && bodyInput.text.trim().length > 0
                    icon.source: "image://theme/icon-m-send"
                    onClicked: bulkPage.sendAll()
                }
            }
        }
    }
}
