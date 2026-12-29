// ArchivePage.qml - Offline viewer and manager for locally archived SMS/MMS conversation snapshots.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: archivePage

    // === Archive State & Backend Actions ===
    // Tracks the archive index or currently open snapshot and paginates archived messages from Python.
    property var archives: []
    property string viewingId: ""
    property string viewingTitle: ""
    property var viewingMessages: []
    property int viewingOffset: 0
    property bool viewingHasMore: false

    function loadList() {
        viewingId = ""
        viewingMessages = []
        appWindow.callBackend("list_archives", [], function(res) {
            archivePage.archives = res || []
        })
    }

    function openArchive(arch) {
        viewingId = arch.id
        viewingTitle = arch.title || arch.id
        viewingOffset = 0
        viewingMessages = []
        loadMoreMessages()
    }

    function loadMoreMessages() {
        appWindow.callBackend("read_archive", [viewingId, 40, viewingOffset], function(res) {
            if (res && res.ok) {
                viewingMessages = viewingMessages.concat(res.messages || [])
                viewingOffset = viewingMessages.length
                viewingHasMore = !!res.hasMore
            }
        })
    }

    function removeArchive(aid) {
        appWindow.callBackend("delete_archive", [aid], function() {
            loadList()
        })
    }

    Component.onCompleted: loadList()
    Component.onDestruction: {
        archives = []
        viewingMessages = []
        gc()
    }

    // === Archive Index & Message Reader List ===
    // Switches between listing saved archives and rendering the paginated messages of a selected archive.
    SilicaListView {
        id: listView
        anchors.fill: parent
        cacheBuffer: 260
        model: archivePage.viewingId.length > 0 ? archivePage.viewingMessages : archivePage.archives

        PullDownMenu {
            MenuItem {
                visible: archivePage.viewingId.length > 0
                text: appWindow.tr("back_to_archives")
                onClicked: archivePage.loadList()
            }
            MenuItem {
                visible: archivePage.viewingId.length > 0 && archivePage.viewingHasMore
                text: appWindow.tr("load_next_40")
                onClicked: archivePage.loadMoreMessages()
            }
            MenuItem {
                visible: archivePage.viewingId.length === 0
                text: appWindow.tr("refresh")
                onClicked: archivePage.loadList()
            }
        }

        header: PageHeader {
            title: archivePage.viewingId.length > 0 ? archivePage.viewingTitle : appWindow.tr("archived_messages")
            description: archivePage.viewingId.length > 0
                         ? appWindow.trFmt("loaded_count", { count: archivePage.viewingMessages.length })
                         : "~/.local/share/harbour-tech-message/archive/"
        }

        ViewPlaceholder {
            enabled: listView.count === 0
            text: archivePage.viewingId.length > 0 ? appWindow.tr("archive_empty") : appWindow.tr("no_archives_yet")
            hintText: archivePage.viewingId.length > 0
                      ? ""
                      : appWindow.tr("no_archives_hint")
        }

        delegate: ListItem {
            id: archItem
            width: listView.width
            contentHeight: archivePage.viewingId.length > 0
                           ? (msgCol.height + Theme.paddingMedium)
                           : Theme.itemSizeMedium

            menu: ContextMenu {
                enabled: archivePage.viewingId.length === 0
                MenuItem {
                    text: appWindow.tr("delete_archive")
                    onClicked: {
                        var aid = modelData.id
                        archItem.remorseAction(appWindow.tr("deleting_archive"), function() {
                            archivePage.removeArchive(aid)
                        })
                    }
                }
            }

            onClicked: {
                if (archivePage.viewingId.length === 0) {
                    archivePage.openArchive(modelData)
                }
            }

            Column {
                visible: archivePage.viewingId.length === 0
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }

                Label {
                    width: parent.width
                    text: (modelData && modelData.title) ? modelData.title : ""
                    font.pixelSize: Theme.fontSizeMedium
                    color: archItem.highlighted ? Theme.highlightColor : Theme.primaryColor
                    truncationMode: TruncationMode.Fade
                }

                Label {
                    width: parent.width
                    text: modelData
                          ? appWindow.trFmt("messages_count_meta", {
                                count: modelData.count || 0,
                                date: modelData.archivedAt || ""
                            })
                          : ""
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryColor
                }
            }

            Column {
                id: msgCol
                visible: archivePage.viewingId.length > 0
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }
                spacing: 4

                Label {
                    width: parent.width
                    text: modelData
                          ? ((modelData.direction === "sent"
                              ? appWindow.tr("you")
                              : (modelData.remoteUid || appWindow.tr("contact")))
                             + " • " + (modelData.startTime || ""))
                          : ""
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: (modelData && modelData.direction === "sent") ? Theme.highlightColor : Theme.secondaryHighlightColor
                }

                Label {
                    width: parent.width
                    text: (modelData && modelData.freeText) ? modelData.freeText : appWindow.tr("mms_attachment_tag")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.primaryColor
                    wrapMode: Text.Wrap
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
