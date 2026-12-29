// SafeFilePickerPage.qml - Sandboxed file browser limited to user-safe directories for MMS attachments.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: filePickerPage

    // === Browser State & Directory Entries ===
    // Tracks navigation breadcrumbs, current directory metadata, and transformed list items.
    signal fileSelected(string filePath)

    property bool loading: true
    property bool isRoot: true
    property bool canGoUp: false
    property string currentPath: ""
    property string parentPath: ""
    property string currentFolderKey: ""
    property string currentName: ""
    property string breadcrumb: ""
    property string statusHint: ""
    property var entries: []

    // === Directory Loading & Entry Transformation ===
    // Requests safe folder listings from Python and maps file types to Sailfish theme icons.
    function _rebuildEntries(res) {
        var list = []
        if (res.canGoUp) {
            var parentTitle = res.parentPath.length === 0
                              ? appWindow.tr("safe_folders")
                              : res.parentPath.split("/").pop()
            list.push({
                "entryType": "up",
                "path": res.parentPath,
                "title": appWindow.trFmt("parent_folder", { name: parentTitle }),
                "subtitle": "",
                "icon": "image://theme/icon-m-back",
                "tooLarge": false,
                "isEmpty": false
            })
        }
        var folders = res.folders || []
        for (var i = 0; i < folders.length; i++) {
            var d = folders[i]
            var dTitle = d.folderKey ? appWindow.folderLabel(d.folderKey, d.name) : d.name
            list.push({
                "entryType": "folder",
                "path": d.path,
                "title": dTitle,
                "subtitle": appWindow.trFmt("items_count", { count: d.itemCount || 0 }),
                "icon": "image://theme/icon-m-folder",
                "tooLarge": false,
                "isEmpty": false
            })
        }
        var files = res.files || []
        var suffix = (Theme.colorScheme === Theme.DarkOnLight) ? "-dark" : "-light"
        for (var j = 0; j < files.length; j++) {
            var f = files[j]
            var iconName = "image://theme/icon-m-file-other" + suffix
            if (f.kind === "image") iconName = "image://theme/icon-m-file-image"
            else if (f.kind === "pdf") iconName = "image://theme/icon-m-file-pdf" + suffix
            else if (f.kind === "document") iconName = "image://theme/icon-m-file-document" + suffix
            else if (f.kind === "audio") iconName = "image://theme/icon-m-file-audio"
            else if (f.kind === "video") iconName = "image://theme/icon-m-file-video"
            else if (f.kind === "archive") iconName = "image://theme/icon-m-file-archive-folder"

            list.push({
                "entryType": "file",
                "path": f.path,
                "title": f.name,
                "subtitle": f.tooLarge
                            ? (f.sizeText + " • " + appWindow.tr("too_large_badge"))
                            : f.sizeText,
                "icon": iconName,
                "isImage": !!f.isImage,
                "tooLarge": !!f.tooLarge,
                "isEmpty": !!f.isEmpty,
                "sizeText": f.sizeText || ""
            })
        }
        entries = list
    }

    function openDir(pathStr) {
        loading = true
        statusHint = ""
        appWindow.callBackend("list_safe_files", [pathStr || ""], function(res) {
            filePickerPage.loading = false
            if (!res || !res.ok) return
            filePickerPage.isRoot = !!res.isRoot
            filePickerPage.canGoUp = !!res.canGoUp
            filePickerPage.currentPath = res.currentPath || ""
            filePickerPage.parentPath = res.parentPath || ""
            filePickerPage.currentFolderKey = res.currentFolderKey || ""
            filePickerPage.currentName = res.currentName || ""
            filePickerPage.breadcrumb = res.breadcrumb || ""
            filePickerPage._rebuildEntries(res)
        })
    }

    function showNotice(msg) {
        statusHint = msg
        noticeTimer.restart()
    }

    Timer {
        id: noticeTimer
        interval: 3000
        onTriggered: filePickerPage.statusHint = ""
    }

    Component.onCompleted: openDir("")

    Component.onDestruction: {
        entries = []
        gc()
    }

    // === File & Folder List View ===
    // Displays navigable directories, image thumbnails, size warnings, and selection actions.
    SilicaListView {
        id: listView
        anchors.fill: parent
        clip: true
        cacheBuffer: 260
        model: filePickerPage.entries

        PullDownMenu {
            MenuItem {
                visible: !filePickerPage.isRoot
                text: appWindow.tr("safe_folders")
                onClicked: filePickerPage.openDir("")
            }
            MenuItem {
                text: appWindow.tr("refresh")
                onClicked: filePickerPage.openDir(filePickerPage.currentPath)
            }
        }

        header: PageHeader {
            title: filePickerPage.isRoot
                   ? appWindow.tr("select_file_title")
                   : (filePickerPage.breadcrumb.length > 0
                      ? filePickerPage.currentName
                      : appWindow.folderLabel(filePickerPage.currentFolderKey, filePickerPage.currentName))
            description: filePickerPage.statusHint.length > 0
                         ? filePickerPage.statusHint
                         : (filePickerPage.isRoot
                            ? appWindow.tr("max_size_hint")
                            : (appWindow.folderLabel(filePickerPage.currentFolderKey, filePickerPage.currentName)
                               + (filePickerPage.breadcrumb.length > 0 ? (" / " + filePickerPage.breadcrumb) : "")))
        }

        BusyIndicator {
            anchors.centerIn: parent
            size: BusyIndicatorSize.Large
            running: filePickerPage.loading && filePickerPage.entries.length === 0
            visible: running
        }

        ViewPlaceholder {
            enabled: !filePickerPage.loading
                     && (filePickerPage.entries.length === 0
                         || (filePickerPage.canGoUp && filePickerPage.entries.length === 1))
            text: filePickerPage.isRoot
                  ? appWindow.tr("no_safe_folders")
                  : appWindow.tr("no_files_in_folder")
            verticalOffset: filePickerPage.canGoUp ? Theme.itemSizeMedium : 0
        }

        delegate: BackgroundItem {
            id: rowItem
            width: listView.width
            height: modelData.entryType === "up" ? Theme.itemSizeSmall : Theme.itemSizeMedium

            property bool disabledFile: modelData.entryType === "file" && (modelData.tooLarge || modelData.isEmpty)

            onClicked: {
                if (!modelData) return
                if (modelData.entryType === "up" || modelData.entryType === "folder") {
                    filePickerPage.openDir(modelData.path)
                } else if (modelData.entryType === "file") {
                    if (modelData.isEmpty) {
                        filePickerPage.showNotice(appWindow.tr("file_empty_toast"))
                        return
                    }
                    if (modelData.tooLarge) {
                        filePickerPage.showNotice(appWindow.trFmt("err_too_large", {
                            size: modelData.sizeText || "> 10 MB"
                        }))
                        return
                    }
                    filePickerPage.fileSelected(modelData.path)
                    pageStack.pop()
                }
            }

            Row {
                anchors {
                    fill: parent
                    leftMargin: Theme.horizontalPageMargin
                    rightMargin: Theme.horizontalPageMargin
                }
                spacing: Theme.paddingMedium

                // Thumbnail for images, native Sailfish icon for folders & other files
                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.iconSizeMedium
                    height: Theme.iconSizeMedium

                    Image {
                        visible: !modelData.isImage
                        anchors.centerIn: parent
                        source: modelData.icon
                        width: Theme.iconSizeMedium
                        height: Theme.iconSizeMedium
                        opacity: rowItem.disabledFile ? 0.45 : 1.0
                    }

                    Image {
                        visible: !!modelData.isImage
                        anchors.fill: parent
                        source: modelData.isImage ? ("file://" + modelData.path) : ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: false
                        sourceSize.width: 96
                        sourceSize.height: 96
                        opacity: rowItem.disabledFile ? 0.45 : 1.0
                    }
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Theme.iconSizeMedium - Theme.paddingMedium
                    spacing: 2

                    Label {
                        width: parent.width
                        text: modelData.title
                        font.pixelSize: modelData.entryType === "up" ? Theme.fontSizeSmall : Theme.fontSizeMedium
                        color: rowItem.disabledFile
                               ? Theme.secondaryColor
                               : (rowItem.highlighted ? Theme.highlightColor : Theme.primaryColor)
                        truncationMode: TruncationMode.Fade
                    }

                    Label {
                        visible: modelData.subtitle && modelData.subtitle.length > 0
                        width: parent.width
                        text: modelData.subtitle
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: modelData.tooLarge ? Theme.errorColor : Theme.secondaryColor
                        truncationMode: TruncationMode.Fade
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
