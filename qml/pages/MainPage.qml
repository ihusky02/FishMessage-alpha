// MainPage.qml - Primary SMS/MMS conversation inbox with multi-select archiving, deletion, and navigation.
import QtQuick 2.0
import Sailfish.Silica 1.0
import org.nemomobile.commhistory 1.0

Page {
    id: mainPage

    // === Multi-Selection & Batch Thread Operations ===
    // Manages thread selection state for batch archiving or deleting conversations from commhistory.
    property bool selectionMode: false
    property var selectedIndices: ({})
    property int selectedCount: 0
    property string statusBanner: ""

    function _cloneMap(src) {
        var out = {}
        if (src) {
            for (var k in src) {
                if (src.hasOwnProperty(k)) out[k] = src[k]
            }
        }
        return out
    }

    function toggleSelection(idx) {
        var key = String(idx)
        var m = _cloneMap(selectedIndices)
        if (m[key]) {
            delete m[key]
        } else {
            m[key] = true
        }
        selectedIndices = m
        selectedCount = Object.keys(m).length
        if (selectedCount === 0) selectionMode = false
    }

    function selectAllThreads() {
        var m = {}
        var c = groupModel.count
        if (selectedCount === c) {
            selectedIndices = {}
            selectedCount = 0
            return
        }
        for (var i = 0; i < c; i++) {
            m[String(i)] = true
        }
        selectedIndices = m
        selectedCount = c
    }

    function exitSelection() {
        selectionMode = false
        selectedIndices = {}
        selectedCount = 0
    }

    function deleteSelectedThreads() {
        var indices = Object.keys(selectedIndices).map(function(k) { return parseInt(k, 10) })
        if (indices.length === 0) return
        var groupsToDelete = []
        for (var i = 0; i < indices.length; i++) {
            var cg = groupModel.at(indices[i])
            if (cg) groupsToDelete.push(cg)
        }
        exitSelection()
        remorse.execute(appWindow.trFmt("deleting_conversations", { count: groupsToDelete.length }), function() {
            for (var j = 0; j < groupsToDelete.length; j++) {
                try {
                    var cg = groupsToDelete[j]
                    var glist = cg.groups
                    for (var g = 0; g < glist.length; g++) {
                        glist[g].deleteGroup()
                    }
                } catch (e) {
                    console.warn("deleteGroup error:", e)
                }
            }
        })
    }

    function archiveSelectedThreads(removeAfter) {
        var indices = Object.keys(selectedIndices).map(function(k) { return parseInt(k, 10) })
        if (indices.length === 0) return
        var items = []
        var groupsToDelete = []
        for (var i = 0; i < indices.length; i++) {
            var cg = groupModel.at(indices[i])
            if (!cg) continue
            groupsToDelete.push(cg)
            var title = (cg.displayNames && cg.displayNames.length > 0) ? cg.displayNames.join(", ") : ""
            var rem = ""
            if (cg.groups && cg.groups.length > 0 && cg.groups[0].remoteUids && cg.groups[0].remoteUids.length > 0) {
                rem = cg.groups[0].remoteUids[0]
            }
            items.push({
                "eventId": cg.lastEventId || 0,
                "direction": "received",
                "startTime": appWindow.formatFullTime(cg.startTime),
                "remoteUid": rem,
                "subject": title || rem,
                "freeText": cg.lastMessageText || appWindow.tr("mms_attachment_fallback"),
                "attachments": []
            })
        }
        exitSelection()
        appWindow.callBackend("archive_messages", ["Threads_" + items.length, "", items], function(res) {
            if (res && res.ok) {
                statusBanner = appWindow.trFmt("archived_threads_toast", { count: res.count })
                bannerTimer.restart()
                if (removeAfter) {
                    for (var j = 0; j < groupsToDelete.length; j++) {
                        var glist = groupsToDelete[j].groups
                        for (var g = 0; g < glist.length; g++) {
                            glist[g].deleteGroup()
                        }
                    }
                }
            }
        })
    }

    // === Status Banners & Deduplication Feedback ===
    // Displays temporary confirmation banners and listens for background SMS deduplication results.
    RemorsePopup {
        id: remorse
    }

    Timer {
        id: bannerTimer
        interval: 3500
        onTriggered: mainPage.statusBanner = ""
    }

    Connections {
        target: appWindow
        onDedupeFinished: {
            if (removedCount > 0) {
                mainPage.statusBanner = appWindow.trFmt("removed_duplicates_toast", { count: removedCount })
                bannerTimer.restart()
            } else if (showNotification) {
                mainPage.statusBanner = appWindow.tr("no_duplicates_found")
                bannerTimer.restart()
            }
        }
        onBulkSmsFinished: {
            if (sentCount > 0) {
                mainPage.statusBanner = appWindow.trFmt("bulk_sms_sent_toast", { count: sentCount })
                bannerTimer.restart()
            } else if (totalCount > 0) {
                mainPage.statusBanner = appWindow.tr("sms_send_failed")
                bannerTimer.restart()
            }
        }
    }

    // === Conversation Thread List ===
    // Renders live CommContactGroupModel threads with unread indicators, pull-down navigation, and press-to-select.
    SilicaListView {
        id: threadList
        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            bottom: selectionBar.visible ? selectionBar.top : parent.bottom
        }
        clip: true
        cacheBuffer: 320
        model: groupModel

        PullDownMenu {
            MenuItem {
                text: appWindow.updateAvailable
                      ? appWindow.trFmt("update_available_menu", { ver: appWindow.latestVersion })
                      : appWindow.tr("updates_and_about")
                onClicked: pageStack.push(appWindow.pageUrl("pages/UpdatePage.qml"))
            }
            MenuItem {
                visible: groupModel.count > 0
                text: appWindow.tr("remove_duplicates")
                onClicked: appWindow.runFullDedupe(true)
            }
            MenuItem {
                text: appWindow.tr("archived_messages")
                onClicked: pageStack.push(appWindow.pageUrl("pages/ArchivePage.qml"))
            }
            MenuItem {
                visible: groupModel.count > 0
                text: mainPage.selectionMode ? appWindow.tr("cancel_selection") : appWindow.tr("select_conversations")
                onClicked: {
                    if (mainPage.selectionMode) {
                        mainPage.exitSelection()
                    } else {
                        mainPage.selectionMode = true
                    }
                }
            }
            MenuItem {
                text: appWindow.tr("sg_menu")
                onClicked: pageStack.push(appWindow.pageUrl("pages/SecureGroupsPage.qml"))
            }
            MenuItem {
                text: appWindow.tr("bulk_sms_menu")
                onClicked: pageStack.push(appWindow.pageUrl("pages/BulkSmsPage.qml"))
            }
            MenuItem {
                text: appWindow.tr("new_message")
                onClicked: pageStack.push(appWindow.pageUrl("pages/NewMessagePage.qml"))
            }
        }

        header: Column {
            width: threadList.width

            PageHeader {
                title: mainPage.selectionMode
                       ? appWindow.trFmt("selected_count", { count: mainPage.selectedCount })
                       : "Tech-Message"
                description: mainPage.statusBanner.length > 0
                             ? mainPage.statusBanner
                             : (appWindow.updateAvailable ? appWindow.trFmt("update_banner", { ver: appWindow.latestVersion }) : "")
            }
        }

        ViewPlaceholder {
            enabled: threadList.count === 0
            text: appWindow.tr("no_messages_yet")
            hintText: appWindow.tr("no_messages_hint")
        }

        delegate: BackgroundItem {
            id: rowItem
            width: threadList.width
            height: Theme.itemSizeMedium + Theme.paddingSmall

            property bool isSelected: !!mainPage.selectedIndices[String(index)]
            property var cg: model.contactGroup
            property string remoteAddr: {
                if (model.groups && model.groups.length > 0 && model.groups[0].remoteUids && model.groups[0].remoteUids.length > 0) {
                    return model.groups[0].remoteUids[0]
                }
                return ""
            }
            property string localAddr: {
                if (model.groups && model.groups.length > 0 && model.groups[0].localUid) {
                    return model.groups[0].localUid
                }
                return appWindow.defaultLocalUid()
            }
            property string displayTitle: {
                if (model.contactNames && model.contactNames.length > 0) {
                    return model.contactNames.join(", ")
                }
                if (model.chatName && model.chatName.length > 0) {
                    return model.chatName
                }
                return remoteAddr || appWindow.tr("unknown")
            }

            highlighted: down || isSelected

            onClicked: {
                if (mainPage.selectionMode) {
                    mainPage.toggleSelection(index)
                } else {
                    appWindow.openConversation(cg, displayTitle, localAddr, remoteAddr)
                }
            }

            onPressAndHold: {
                if (!mainPage.selectionMode) {
                    mainPage.selectionMode = true
                }
                mainPage.toggleSelection(index)
            }

            Row {
                anchors {
                    fill: parent
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }
                spacing: Theme.paddingMedium

                Rectangle {
                    visible: mainPage.selectionMode
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.iconSizeSmall
                    height: Theme.iconSizeSmall
                    radius: width / 2
                    color: rowItem.isSelected ? Theme.highlightColor : "transparent"
                    border.color: rowItem.isSelected ? Theme.highlightColor : Theme.secondaryColor
                    border.width: 2

                    Label {
                        anchors.centerIn: parent
                        visible: rowItem.isSelected
                        text: "✓"
                        font.pixelSize: Theme.fontSizeExtraSmall
                        font.bold: true
                        color: Theme.darkPrimaryColor
                    }
                }

                Rectangle {
                    visible: !mainPage.selectionMode && model.unreadMessages > 0
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.paddingSmall * 1.4
                    height: width
                    radius: width / 2
                    color: Theme.highlightColor
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                           - (mainPage.selectionMode ? (Theme.iconSizeSmall + Theme.paddingMedium) : 0)
                           - ((!mainPage.selectionMode && model.unreadMessages > 0) ? (Theme.paddingSmall * 1.4 + Theme.paddingMedium) : 0)
                    spacing: 2

                    Row {
                        width: parent.width
                        spacing: Theme.paddingSmall

                        Label {
                            width: parent.width - timeLbl.width - Theme.paddingSmall
                            text: rowItem.displayTitle
                            font.pixelSize: Theme.fontSizeMedium
                            font.bold: model.unreadMessages > 0
                            color: rowItem.highlighted ? Theme.highlightColor : Theme.primaryColor
                            truncationMode: TruncationMode.Fade
                        }

                        Label {
                            id: timeLbl
                            text: appWindow.formatShortTime(model.startTime)
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.secondaryColor
                        }
                    }

                    Label {
                        width: parent.width
                        text: (model.lastMessageText && model.lastMessageText.length > 0)
                              ? model.lastMessageText.replace(/\n/g, " ")
                              : (model.lastEventType === CommHistory.MMSEvent ? "[MMS]" : "")
                        font.pixelSize: Theme.fontSizeSmall
                        color: model.unreadMessages > 0 ? Theme.primaryColor : Theme.secondaryColor
                        truncationMode: TruncationMode.Fade
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }

    // === Bottom Multi-Selection Action Bar ===
    // Provides select-all, archive, delete, and cancel buttons while multi-selection mode is active.
    Rectangle {
        id: selectionBar
        visible: mainPage.selectionMode
        anchors {
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }
        height: Theme.itemSizeMedium
        color: Theme.rgba(Theme.highlightDimmerColor, 0.94)

        Row {
            anchors.centerIn: parent
            spacing: Theme.paddingLarge * 1.5

            IconButton {
                icon.source: "image://theme/icon-m-acknowledge"
                onClicked: mainPage.selectAllThreads()
            }

            IconButton {
                enabled: mainPage.selectedCount > 0
                icon.source: "image://theme/icon-m-backup"
                onClicked: mainPage.archiveSelectedThreads(false)
            }

            IconButton {
                enabled: mainPage.selectedCount > 0
                icon.source: "image://theme/icon-m-delete"
                onClicked: mainPage.deleteSelectedThreads()
            }

            IconButton {
                icon.source: "image://theme/icon-m-close"
                onClicked: mainPage.exitSelection()
            }
        }
    }
}
