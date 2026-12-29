// ConversationPage.qml - Individual SMS/MMS thread view with selection, archiving, OTP/calendar handoff, and composer.
import QtQuick 2.0
import Sailfish.Silica 1.0
import org.nemomobile.commhistory 1.0

Page {
    id: convPage

    // === Conversation State & CommHistory Model ===
    // Binds to CommConversationModel, reads event roles for bulk selection, and tracks pending MMS attachments.
    property var contactGroup: null
    property string conversationTitle: ""
    property string localUid: ""
    property string remoteUid: ""

    property int messageLimit: 50
    property bool selectionMode: false
    property var selectedMap: ({})   // eventId -> serialized msg snapshot
    property int selectedCount: 0
    property string statusBanner: ""

    // Pending MMS attachment chosen via the paperclip button
    property string attachedPath: ""
    property string attachedName: ""
    property string attachedSizeText: ""
    property bool attachedIsImage: false
    property bool attachedTooLarge: false
    property bool showAttachChoices: false
    property bool showArchiveChoices: false

    CommConversationModel {
        id: convModel
        useBackgroundThread: true
        contactGroup: convPage.contactGroup
        limit: convPage.messageLimit
        onModelReady: convDedupeTimer.restart()
        onRowsInserted: convDedupeTimer.restart()
    }

    // Lightweight role reader for selectAllLoaded() (convModel.event(i) is an opaque C++ value type in Qt 5.6 QML)
    Item {
        visible: false
        width: 0
        height: 0
        Repeater {
            id: convRoleReader
            model: convModel
            delegate: Item {
                property int evId: model.eventId
                property int evDir: model.direction
                property var evStart: model.startTime
                property string evText: model.freeText ? String(model.freeText) : ""
                property string evSubject: model.subject ? String(model.subject) : ""
                property string evRemote: model.remoteUid ? String(model.remoteUid) : ""
                property var evParts: model.messageParts ? model.messageParts : []
            }
        }
    }

    Timer {
        id: convDedupeTimer
        interval: 200
        repeat: false
        onTriggered: {
            if (contactGroup) {
                appWindow.enqueueDedupeGroup(contactGroup)
            }
        }
    }

    // === Read-State Sync & Lifecycle Handlers ===
    // Marks the active thread read when focused and cleans up selection snapshots on page destruction.
    function _markConversationRead() {
        if (contactGroup && Qt.application.active && convPage.status === PageStatus.Active) {
            try { contactGroup.markAsRead() } catch (e) {}
        }
    }

    onStatusChanged: {
        if (status === PageStatus.Active) {
            _markConversationRead()
        }
    }

    Connections {
        target: Qt.application
        onActiveChanged: convPage._markConversationRead()
    }

    Connections {
        target: convPage.contactGroup
        onUnreadMessagesChanged: convPage._markConversationRead()
    }

    Component.onCompleted: {
        if (contactGroup) {
            try { contactGroup.markAsRead() } catch (e) {}
        }
        convDedupeTimer.restart()
    }

    Component.onDestruction: {
        selectedMap = ({})
        selectedCount = 0
        gc()
    }

    Timer {
        id: bannerTimer
        interval: 3500
        onTriggered: convPage.statusBanner = ""
    }

    function showToast(msg) {
        statusBanner = msg
        bannerTimer.restart()
    }

    // === Message Multi-Selection Helpers ===
    // Serializes selected SMS/MMS events for bulk archiving, deletion, or calendar forwarding.
    function _extractAttachments(parts) {
        var out = []
        if (!parts || !parts.length) return out
        for (var i = 0; i < parts.length; i++) {
            var p = parts[i]
            if (!p) continue
            var ct = String(p.contentType || "")
            var pth = String(p.path || "")
            if (pth.length > 0 && ct.indexOf("smil") < 0 && ct.indexOf("text/plain") !== 0) {
                out.push({ "path": pth, "contentType": ct })
            }
        }
        return out
    }

    function _cloneMap(src) {
        var out = {}
        if (src) {
            for (var k in src) {
                if (src.hasOwnProperty(k)) out[k] = src[k]
            }
        }
        return out
    }

    function toggleSelectEvent(evId, direction, startTime, freeText, subject, remote, parts) {
        var key = String(evId)
        var m = _cloneMap(selectedMap)
        if (m[key]) {
            delete m[key]
        } else {
            m[key] = {
                "eventId": evId,
                "direction": (direction === CommHistory.Outbound) ? "sent" : "received",
                "startTime": appWindow.formatFullTime(startTime),
                "freeText": String(freeText || ""),
                "subject": String(subject || ""),
                "remoteUid": String(remote || convPage.remoteUid || ""),
                "attachments": _extractAttachments(parts)
            }
        }
        selectedMap = m
        selectedCount = Object.keys(m).length
        if (selectedCount === 0) {
            selectionMode = false
            showArchiveChoices = false
        }
    }

    function selectAllLoaded() {
        var total = convRoleReader.count
        if (total <= 0) return
        if (selectedCount >= total) {
            selectedMap = ({})
            selectedCount = 0
            return
        }
        var m = {}
        for (var i = 0; i < total; i++) {
            var it = convRoleReader.itemAt(i)
            if (!it || !it.evId) continue
            var key = String(it.evId)
            m[key] = {
                "eventId": it.evId,
                "direction": (it.evDir === CommHistory.Outbound) ? "sent" : "received",
                "startTime": appWindow.formatFullTime(it.evStart),
                "freeText": it.evText,
                "subject": it.evSubject,
                "remoteUid": it.evRemote || convPage.remoteUid || "",
                "attachments": _extractAttachments(it.evParts)
            }
        }
        selectedMap = m
        selectedCount = Object.keys(m).length
    }

    function exitSelection() {
        selectionMode = false
        showArchiveChoices = false
        selectedMap = ({})
        selectedCount = 0
    }

    // === OTP & Tech-Calendar Smart Action Handoff ===
    // Detects one-time verification codes and date/time appointments to forward them to Tech-Web or Tech-Calendar.
    function extractOtpPreview(text) {
        if (!text) return ""
        var s = String(text)
        var gm = s.match(/\bG-([0-9]{4,8})\b/)
        if (gm && gm[1]) return gm[1]
        if (!/(kod|code|weryfik|verif|otp|pin|2fa|logow|potwierdz|jednoraz|security|haslo|hasło|auth|token|passcode|login|google|bank|blik|autoryz)/i.test(s)) {
            return ""
        }
        var clean = s.replace(/https?:\/\/\S+/g, " ").replace(/\+[0-9][0-9\s-]{7,}/g, " ")
        var m = clean.match(/(?:^|[^0-9A-Za-z])([0-9]{6})(?:[^0-9A-Za-z]|$)/)
        if (m && m[1]) return m[1]
        var m2 = clean.match(/(?:^|[^0-9A-Za-z])([0-9]{4,8})(?:[^0-9A-Za-z]|$)/)
        return (m2 && m2[1]) ? m2[1] : ""
    }

    function sendOtpToTechWeb(code) {
        if (!code || !/^[0-9]{4,8}$/.test(code)) return
        var sender = convPage.conversationTitle || convPage.remoteUid || "SMS"
        appWindow.callBackend("publish_otp_handoff", [code, sender], function(res) {
            if (res && res.ok) {
                showToast("Tech-Web OTP: " + res.code)
            }
        })
    }

    function extractCalendarPreview(text) {
        if (!text) return ""
        var s = String(text)
        var clean = s.replace(/https?:\/\/\S+/g, " ")
        var dateM = clean.match(/\b(20[2-9]\d-[01]\d-[0-3]\d|[0-3]?\d[./-][01]?\d(?:[./-](?:20[2-9]\d|\d{2}))?)\b/)
        var relM = clean.match(/\b(pojutrze|jutro|tomorrow|dziś|dzisiaj|today|poniedziałek|wtorek|środ[aę]|czwartek|piątek|sobot[aę]|niedziel[aę]|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b/i)
        var timeM = clean.match(/(?:(?:godz\.?|o|at)\s*)?\b([01]?\d|2[0-3]):([0-5]\d)\b/i)
        var kwM = clean.match(/\b(wizyt\w*|spotkan\w*|rezerwacj\w*|termin\w*|lot\b|poci[aą]g\w*|lekarz\w*|dentyst\w*|stomatolog\w*|odbi[oó]r\w*|kurier\w*|paczk\w*|appointment|meeting|booking|reservation|flight|doctor|dentist|delivery)\b/i)

        if (!dateM && !timeM && !(relM && kwM)) return ""
        // Avoid matching plain OTP SMS that only mention a year or short code
        if (!kwM && !(dateM && timeM) && !(relM && timeM)) return ""

        var parts = []
        if (dateM && dateM[1]) parts.push(dateM[1])
        else if (relM && relM[1]) parts.push(relM[1])
        if (timeM && timeM[1] !== undefined) parts.push(timeM[1] + ":" + timeM[2])
        return parts.join(", ")
    }

    function sendMessageToCalendar(text, phone) {
        var sender = convPage.conversationTitle || convPage.remoteUid || "SMS"
        var ph = phone || convPage.remoteUid || ""
        appWindow.callBackend("send_sms_to_calendar", [String(text || ""), sender, ph], function(res) {
            if (res && res.ok) {
                if (res.transport === "dbus") {
                    showToast(appWindow.tr("cal_sent_toast"))
                } else {
                    showToast(appWindow.tr("cal_inbox_toast"))
                }
            } else {
                showToast(appWindow.tr("cal_send_failed"))
            }
        })
    }

    function sendIcsToCalendar(filePath) {
        if (!filePath) return
        appWindow.callBackend("send_ics_to_calendar", [String(filePath)], function(res) {
            if (res && res.ok) {
                showToast(res.transport === "dbus" ? appWindow.tr("cal_sent_toast") : appWindow.tr("cal_inbox_toast"))
            } else {
                showToast(appWindow.tr("cal_send_failed"))
            }
        })
    }

    function sendSelectedMessageToCalendar() {
        var keys = Object.keys(selectedMap)
        if (keys.length !== 1) return
        var obj = selectedMap[keys[0]]
        exitSelection()
        if (!obj) return
        var parts = obj.parts || []
        for (var i = 0; i < parts.length; i++) {
            var p = parts[i]
            if (p && p.path && (/\.ics$/i.test(String(p.path)) || String(p.contentType || "").indexOf("text/calendar") >= 0)) {
                sendIcsToCalendar(p.path)
                return
            }
        }
        sendMessageToCalendar(obj.text || obj.subject || "", obj.remoteUid || convPage.remoteUid || "")
    }

    // === Message Deletion, Archiving & Attachment Dispatch ===
    // Executes bulk delete/archive actions, opens safe media pickers, and sends outgoing SMS or MMS messages.
    function deleteSelectedMessages() {
        var keys = Object.keys(selectedMap)
        if (keys.length === 0) return
        var ids = keys.map(function(k) { return parseInt(k, 10) })
        exitSelection()
        remorse.execute(appWindow.trFmt("deleting_messages", { count: ids.length }), function() {
            for (var i = 0; i < ids.length; i++) {
                try {
                    convModel.deleteEvent(ids[i])
                } catch (e) {
                    console.warn("deleteEvent failed:", ids[i], e)
                }
            }
            showToast(appWindow.trFmt("deleted_messages", { count: ids.length }))
        })
    }

    function archiveSelectedMessages(deleteAfter) {
        var keys = Object.keys(selectedMap)
        if (keys.length === 0) return
        var items = []
        var ids = []
        for (var i = 0; i < keys.length; i++) {
            var obj = selectedMap[keys[i]]
            items.push(obj)
            ids.push(parseInt(keys[i], 10))
        }
        exitSelection()
        appWindow.callBackend("archive_messages", [conversationTitle, remoteUid, items], function(res) {
            if (res && res.ok) {
                if (deleteAfter) {
                    for (var j = 0; j < ids.length; j++) {
                        try { convModel.deleteEvent(ids[j]) } catch (e) {}
                    }
                    showToast(appWindow.trFmt("archived_removed_messages", { count: res.count }))
                } else {
                    showToast(appWindow.trFmt("archived_messages_toast", { count: res.count }))
                }
            } else {
                showToast(appWindow.tr("archive_failed"))
            }
        })
    }

    function clearAttachment() {
        attachedPath = ""
        attachedName = ""
        attachedSizeText = ""
        attachedIsImage = false
        attachedTooLarge = false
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
                attachedTooLarge = !!info.tooLargeWarning
            } else {
                showToast(appWindow.formatAttachmentError(info))
            }
        })
    }

    function openImagePicker() {
        showAttachChoices = false
        var picker = pageStack.push(appWindow.pageUrl("pages/SafeImagePickerPage.qml"))
        if (picker) {
            picker.fileSelected.connect(function(path) {
                convPage.setAttachmentFromUrl(path)
            })
        }
    }

    function openFilePicker() {
        showAttachChoices = false
        var picker = pageStack.push(appWindow.pageUrl("pages/SafeFilePickerPage.qml"))
        if (picker) {
            picker.fileSelected.connect(function(path) {
                convPage.setAttachmentFromUrl(path)
            })
        }
    }

    function sendCurrentMessage() {
        var txt = messageInput.text
        var hasAtt = attachedPath.length > 0
        var hasTxt = txt.trim().length > 0
        if (!hasAtt && !hasTxt) return

        var ok = false
        if (hasAtt) {
            ok = appWindow.sendMms([remoteUid], attachedPath, txt)
            if (ok) {
                clearAttachment()
                messageInput.text = ""
                showToast(appWindow.tr("sending_mms"))
            } else {
                showToast(appWindow.tr("mms_send_failed"))
            }
        } else {
            var gid = -1
            if (contactGroup && contactGroup.groups && contactGroup.groups.length > 0 && contactGroup.groups[0].id !== undefined) {
                gid = contactGroup.groups[0].id
            }
            ok = appWindow.sendSms(localUid, remoteUid, txt, gid)
            if (ok) {
                messageInput.text = ""
            } else {
                showToast(appWindow.tr("sms_send_failed"))
            }
        }
    }

    // === Thread Header & Bottom-to-Top Message List ===
    // Renders SMS/MMS bubbles, inline media/ICS parts, smart action pills, and selection checkboxes.
    RemorsePopup {
        id: remorse
    }

    PageHeader {
        id: pageHdr
        title: convPage.selectionMode
               ? appWindow.trFmt("selected_count", { count: convPage.selectedCount })
               : (convPage.conversationTitle || convPage.remoteUid || appWindow.tr("conversation"))
        description: convPage.statusBanner.length > 0
                     ? convPage.statusBanner
                     : (convPage.conversationTitle !== convPage.remoteUid ? convPage.remoteUid : "")
    }

    SilicaListView {
        id: msgList
        anchors {
            top: pageHdr.bottom
            left: parent.left
            right: parent.right
            bottom: bottomArea.top
        }
        clip: true
        cacheBuffer: 320
        verticalLayoutDirection: ListView.BottomToTop
        model: convModel
        spacing: Theme.paddingSmall

        PullDownMenu {
            MenuItem {
                text: convPage.selectionMode ? appWindow.tr("cancel_selection") : appWindow.tr("select_messages")
                onClicked: {
                    if (convPage.selectionMode) convPage.exitSelection()
                    else convPage.selectionMode = true
                }
            }
            MenuItem {
                visible: convModel.rowCount() >= convPage.messageLimit
                text: appWindow.tr("load_older_messages")
                onClicked: convPage.messageLimit += 50
            }
            MenuItem {
                text: appWindow.tr("archived_messages")
                onClicked: pageStack.push(appWindow.pageUrl("pages/ArchivePage.qml"))
            }
        }

        delegate: Item {
            id: bubbleWrap
            width: msgList.width
            height: bubbleCol.height + Theme.paddingSmall

            property bool isOutbound: model.direction === CommHistory.Outbound
            property bool isSelected: !!convPage.selectedMap[String(model.eventId)]
            property var partsList: model.messageParts ? model.messageParts : []

            BackgroundItem {
                anchors.fill: parent
                highlighted: down || bubbleWrap.isSelected

                onClicked: {
                    if (convPage.selectionMode) {
                        convPage.toggleSelectEvent(
                            model.eventId,
                            model.direction,
                            model.startTime,
                            model.freeText,
                            model.subject,
                            model.remoteUid,
                            bubbleWrap.partsList
                        )
                    }
                }

                onPressAndHold: {
                    if (!convPage.selectionMode) convPage.selectionMode = true
                    convPage.toggleSelectEvent(
                        model.eventId,
                        model.direction,
                        model.startTime,
                        model.freeText,
                        model.subject,
                        model.remoteUid,
                        bubbleWrap.partsList
                    )
                }

                Row {
                    id: bubbleCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        leftMargin: Theme.horizontalPageMargin
                        rightMargin: Theme.horizontalPageMargin
                    }
                    layoutDirection: bubbleWrap.isOutbound ? Qt.RightToLeft : Qt.LeftToRight
                    spacing: Theme.paddingSmall

                    Rectangle {
                        visible: convPage.selectionMode
                        anchors.verticalCenter: parent.verticalCenter
                        width: Theme.iconSizeSmall
                        height: Theme.iconSizeSmall
                        radius: width / 2
                        color: bubbleWrap.isSelected ? Theme.highlightColor : "transparent"
                        border.color: bubbleWrap.isSelected ? Theme.highlightColor : Theme.secondaryColor
                        border.width: 2

                        Label {
                            anchors.centerIn: parent
                            visible: bubbleWrap.isSelected
                            text: "✓"
                            font.pixelSize: Theme.fontSizeExtraSmall
                            font.bold: true
                            color: Theme.darkPrimaryColor
                        }
                    }

                    Rectangle {
                        id: bubbleRect
                        width: Math.min(parent.width * (convPage.selectionMode ? 0.78 : 0.84), Math.max(Theme.itemSizeExtraLarge * 1.4, innerCol.implicitWidth + Theme.paddingLarge * 1.4))
                        height: innerCol.height + Theme.paddingMedium * 1.6
                        radius: Theme.paddingMedium
                        color: bubbleWrap.isSelected
                               ? Theme.rgba(Theme.highlightBackgroundColor, 0.42)
                               : (bubbleWrap.isOutbound
                                  ? Theme.rgba(Theme.highlightBackgroundColor, 0.24)
                                  : Theme.rgba(Theme.secondaryHighlightColor, 0.12))
                        border.width: bubbleWrap.isSelected ? 2 : 0
                        border.color: Theme.highlightColor

                        Column {
                            id: innerCol
                            anchors {
                                left: parent.left
                                right: parent.right
                                verticalCenter: parent.verticalCenter
                                leftMargin: Theme.paddingMedium
                                rightMargin: Theme.paddingMedium
                            }
                            spacing: Theme.paddingSmall / 2

                            Label {
                                visible: model.subject && model.subject.length > 0
                                width: parent.width
                                text: model.subject || ""
                                font.pixelSize: Theme.fontSizeSmall
                                font.bold: true
                                color: Theme.highlightColor
                                wrapMode: Text.Wrap
                            }

                            Repeater {
                                model: bubbleWrap.partsList
                                delegate: Item {
                                    property string ct: modelData && modelData.contentType ? String(modelData.contentType) : ""
                                    property string pth: modelData && modelData.path ? String(modelData.path) : ""
                                    property bool showPart: pth.length > 0 && ct.indexOf("smil") < 0 && ct.indexOf("text/plain") !== 0
                                    property bool isImg: ct.indexOf("image/") === 0
                                    property bool isIcs: ct.indexOf("text/calendar") >= 0 || /\.ics$/i.test(pth)

                                    visible: showPart
                                    width: innerCol.width
                                    height: showPart ? (isImg ? imgThumb.height + Theme.paddingSmall : fileLbl.height + Theme.paddingSmall) : 0

                                    Image {
                                        id: imgThumb
                                        visible: isImg && showPart
                                        width: Math.min(parent.width, Theme.itemSizeHuge * 2.2)
                                        height: visible ? Math.min(Theme.itemSizeHuge * 2.2, width * 0.75) : 0
                                        source: isImg ? ("file://" + pth) : ""
                                        fillMode: Image.PreserveAspectCrop
                                        clip: true
                                        asynchronous: true
                                        cache: false
                                        sourceSize.width: 360
                                        sourceSize.height: 360
                                    }

                                    BackgroundItem {
                                        id: fileLbl
                                        visible: !isImg && showPart
                                        width: parent.width
                                        height: fileLblText.implicitHeight + Theme.paddingSmall
                                        enabled: isIcs && !convPage.selectionMode
                                        onClicked: if (isIcs) convPage.sendIcsToCalendar(pth)

                                        Label {
                                            id: fileLblText
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width
                                            text: (isIcs ? "📅 " : "📎 ") + pth.split("/").pop()
                                                  + (isIcs ? (" • " + appWindow.tr("cal_open_ics")) : "")
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: isIcs ? "#2ee59d" : Theme.highlightColor
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                }
                            }

                            Label {
                                visible: model.freeText && model.freeText.length > 0
                                width: parent.width
                                text: model.freeText || ""
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.primaryColor
                                wrapMode: Text.Wrap
                            }

                            BackgroundItem {
                                property string otpCode: (!bubbleWrap.isOutbound && !convPage.selectionMode && model.freeText)
                                                         ? convPage.extractOtpPreview(model.freeText)
                                                         : ""
                                visible: otpCode.length >= 4
                                width: parent.width
                                height: visible ? (Theme.itemSizeExtraSmall * 0.85) : 0
                                onClicked: convPage.sendOtpToTechWeb(otpCode)

                                Rectangle {
                                    anchors.fill: parent
                                    radius: Theme.paddingSmall
                                    color: parent.highlighted
                                           ? Theme.rgba("#00e5ff", 0.34)
                                           : Theme.rgba("#00e5ff", 0.16)
                                    border.width: 1
                                    border.color: Theme.rgba("#00e5ff", 0.55)

                                    Label {
                                        anchors.centerIn: parent
                                        text: "Tech-Web: " + parent.parent.otpCode
                                        font.pixelSize: Theme.fontSizeExtraSmall
                                        font.bold: true
                                        color: "#00e5ff"
                                    }
                                }
                            }

                            BackgroundItem {
                                property string calHint: (!convPage.selectionMode && model.freeText)
                                                         ? convPage.extractCalendarPreview(model.freeText)
                                                         : ""
                                visible: calHint.length > 0
                                width: parent.width
                                height: visible ? (Theme.itemSizeExtraSmall * 0.85) : 0
                                onClicked: convPage.sendMessageToCalendar(model.freeText, model.remoteUid)

                                Rectangle {
                                    anchors.fill: parent
                                    radius: Theme.paddingSmall
                                    color: parent.highlighted
                                           ? Theme.rgba("#2ee59d", 0.30)
                                           : Theme.rgba("#2ee59d", 0.14)
                                    border.width: 1
                                    border.color: Theme.rgba("#2ee59d", 0.50)

                                    Label {
                                        anchors {
                                            verticalCenter: parent.verticalCenter
                                            left: parent.left
                                            right: parent.right
                                            leftMargin: Theme.paddingSmall
                                            rightMargin: Theme.paddingSmall
                                        }
                                        horizontalAlignment: Text.AlignHCenter
                                        truncationMode: TruncationMode.Fade
                                        text: "📅 " + appWindow.tr("cal_add_pill") + " (" + parent.parent.calHint + ")"
                                        font.pixelSize: Theme.fontSizeExtraSmall
                                        font.bold: true
                                        color: "#2ee59d"
                                    }
                                }
                            }

                            Label {
                                width: parent.width
                                horizontalAlignment: Text.AlignRight
                                text: appWindow.formatFullTime(model.startTime)
                                      + (model.eventType === CommHistory.MMSEvent ? " • MMS" : "")
                                font.pixelSize: Theme.fontSizeTiny
                                color: Theme.secondaryColor
                            }
                        }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }

    // === Bottom Selection Bar & Message Composer Dock ===
    // Switches between bulk selection controls and the paperclip attachment / SMS-MMS input dock.
    Column {
        id: bottomArea
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }

        Rectangle {
            visible: convPage.selectionMode && convPage.showArchiveChoices
            width: parent.width
            height: archiveChoiceRow.height + Theme.paddingMedium
            color: Theme.rgba(Theme.highlightDimmerColor, 0.96)

            Row {
                id: archiveChoiceRow
                anchors.centerIn: parent
                spacing: Theme.paddingMedium

                Button {
                    text: appWindow.tr("archive_copy")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: convPage.archiveSelectedMessages(false)
                }

                Button {
                    text: appWindow.tr("archive_and_delete")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: convPage.archiveSelectedMessages(true)
                }
            }
        }

        Rectangle {
            visible: convPage.selectionMode
            width: parent.width
            height: Theme.itemSizeMedium
            color: Theme.rgba(Theme.highlightDimmerColor, 0.94)

            Row {
                anchors.centerIn: parent
                spacing: Theme.paddingLarge * 1.4

                IconButton {
                    icon.source: "image://theme/icon-m-acknowledge"
                    onClicked: convPage.selectAllLoaded()
                }

                IconButton {
                    enabled: convPage.selectedCount === 1
                    icon.source: "image://theme/icon-m-date"
                    onClicked: convPage.sendSelectedMessageToCalendar()
                }

                IconButton {
                    enabled: convPage.selectedCount > 0
                    icon.source: "image://theme/icon-m-backup"
                    onClicked: convPage.showArchiveChoices = !convPage.showArchiveChoices
                }

                IconButton {
                    enabled: convPage.selectedCount > 0
                    icon.source: "image://theme/icon-m-delete"
                    onClicked: convPage.deleteSelectedMessages()
                }

                IconButton {
                    icon.source: "image://theme/icon-m-close"
                    onClicked: convPage.exitSelection()
                }
            }
        }

        Rectangle {
            visible: !convPage.selectionMode && convPage.showAttachChoices
            width: parent.width
            height: attachChoiceRow.height + Theme.paddingMedium
            color: Theme.rgba(Theme.highlightDimmerColor, 0.96)

            Row {
                id: attachChoiceRow
                anchors.centerIn: parent
                spacing: Theme.paddingMedium

                Button {
                    text: appWindow.tr("photo_image")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: convPage.openImagePicker()
                }

                Button {
                    text: appWindow.tr("any_file")
                    preferredWidth: Theme.buttonWidthSmall
                    onClicked: convPage.openFilePicker()
                }
            }
        }

        Rectangle {
            visible: !convPage.selectionMode && convPage.attachedPath.length > 0
            width: parent.width
            height: Theme.itemSizeSmall + Theme.paddingSmall
            color: Theme.rgba(Theme.highlightBackgroundColor, 0.18)

            Row {
                anchors {
                    fill: parent
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.paddingSmall
                }
                spacing: Theme.paddingMedium

                Image {
                    visible: convPage.attachedIsImage
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.iconSizeMedium
                    height: Theme.iconSizeMedium
                    source: convPage.attachedIsImage ? ("file://" + convPage.attachedPath) : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    sourceSize.width: 88
                    sourceSize.height: 88
                }

                Image {
                    visible: !convPage.attachedIsImage
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.iconSizeMedium
                    height: Theme.iconSizeMedium
                    source: "image://theme/icon-m-file-document" + (Theme.colorScheme === Theme.DarkOnLight ? "-dark" : "-light")
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Theme.iconSizeMedium - removeAttBtn.width - Theme.paddingMedium * 2

                    Label {
                        width: parent.width
                        text: convPage.attachedName
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.primaryColor
                        truncationMode: TruncationMode.Fade
                    }

                    Label {
                        width: parent.width
                        text: appWindow.trFmt("mms_size_label", { size: convPage.attachedSizeText })
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.highlightColor
                    }
                }

                IconButton {
                    id: removeAttBtn
                    anchors.verticalCenter: parent.verticalCenter
                    icon.source: "image://theme/icon-m-clear"
                    onClicked: convPage.clearAttachment()
                }
            }
        }

        Rectangle {
            visible: !convPage.selectionMode
            width: parent.width
            height: Math.max(Theme.itemSizeMedium, messageInput.height + Theme.paddingSmall)
            color: Theme.rgba(Theme.overlayBackgroundColor, 0.25)

            Row {
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.paddingSmall
                    rightMargin: Theme.paddingSmall
                }
                spacing: 0

                IconButton {
                    id: attachBtn
                    anchors.verticalCenter: parent.verticalCenter
                    icon.source: "image://theme/icon-m-attach"
                    highlighted: down || convPage.showAttachChoices || convPage.attachedPath.length > 0
                    onClicked: convPage.showAttachChoices = !convPage.showAttachChoices
                }

                TextArea {
                    id: messageInput
                    width: parent.width - attachBtn.width - sendBtn.width
                    placeholderText: convPage.attachedPath.length > 0
                                     ? appWindow.tr("add_mms_caption")
                                     : appWindow.tr("write_sms_placeholder")
                    labelVisible: false
                    height: Math.min(Theme.itemSizeLarge * 2.2, Math.max(Theme.itemSizeSmall, implicitHeight))
                }

                IconButton {
                    id: sendBtn
                    anchors.verticalCenter: parent.verticalCenter
                    enabled: messageInput.text.trim().length > 0 || convPage.attachedPath.length > 0
                    icon.source: "image://theme/icon-m-send"
                    onClicked: convPage.sendCurrentMessage()
                }
            }
        }
    }
}
