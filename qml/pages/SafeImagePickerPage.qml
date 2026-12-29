// SafeImagePickerPage.qml - Paginated photo grid restricted to safe user media folders for MMS attachments.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: photoPickerPage

    // === Gallery Pagination & Filter State ===
    // Tracks active folder category, paginated image batches, and size-limit notification banners.
    signal fileSelected(string filePath)

    property bool loading: true
    property string activeCategory: "all"
    property var categories: []
    property var images: []
    property int totalImages: 0
    property bool hasMore: false
    property string statusHint: ""

    readonly property int pageBatchSize: 120
    readonly property int columnCount: isLandscape ? 5 : 3

    // === Backend Image Query Helpers ===
    // Fetches image batches from Python and switches between safe-folder filter categories.
    function loadImages(reset) {
        if (reset) {
            loading = true
            images = []
            hasMore = false
        }
        var offset = reset ? 0 : images.length
        appWindow.callBackend("list_safe_images", [activeCategory, pageBatchSize, offset], function(res) {
            photoPickerPage.loading = false
            if (!res || !res.ok) return
            if (reset) {
                photoPickerPage.images = res.images || []
            } else {
                photoPickerPage.images = photoPickerPage.images.concat(res.images || [])
            }
            photoPickerPage.totalImages = res.total || 0
            photoPickerPage.hasMore = !!res.hasMore
            if (res.categories) {
                photoPickerPage.categories = res.categories
            }
        })
    }

    function selectCategory(catKey) {
        if (activeCategory === catKey) return
        activeCategory = catKey
        loadImages(true)
    }

    function showNotice(msg) {
        statusHint = msg
        noticeTimer.restart()
    }

    Timer {
        id: noticeTimer
        interval: 3000
        onTriggered: photoPickerPage.statusHint = ""
    }

    Component.onCompleted: loadImages(true)

    Component.onDestruction: {
        images = []
        categories = []
        gc()
    }

    // === Header & Category Filter Chip Bar ===
    // Displays photo scan counts and horizontal filter chips for camera, screenshots, and other folders.
    PageHeader {
        id: hdr
        title: appWindow.tr("select_photo_title")
        description: photoPickerPage.statusHint.length > 0
                     ? photoPickerPage.statusHint
                     : (photoPickerPage.loading
                        ? appWindow.tr("scanning_photos")
                        : appWindow.trFmt("photos_found", { count: photoPickerPage.totalImages }))
    }

    // Horizontal safe-folder filter chips (All / Screenshots / Camera / Pictures / Downloads / Documents)
    Flickable {
        id: chipBar
        visible: photoPickerPage.categories.length > 1
        anchors {
            top: hdr.bottom
            left: parent.left
            right: parent.right
        }
        height: visible ? (Theme.itemSizeExtraSmall + Theme.paddingSmall) : 0
        contentWidth: chipRow.width + Theme.horizontalPageMargin * 2
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        clip: true

        Row {
            id: chipRow
            x: Theme.horizontalPageMargin
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.paddingSmall

            Repeater {
                model: photoPickerPage.categories
                delegate: BackgroundItem {
                    id: chipItem
                    property bool isActive: photoPickerPage.activeCategory === modelData.key
                    width: chipLabel.implicitWidth + Theme.paddingMedium * 2
                    height: Theme.itemSizeExtraSmall - Theme.paddingSmall

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.height / 2
                        color: chipItem.isActive
                               ? Theme.rgba(Theme.highlightBackgroundColor, 0.42)
                               : Theme.rgba(Theme.secondaryHighlightColor, 0.14)
                        border.width: chipItem.isActive ? 2 : 1
                        border.color: chipItem.isActive ? Theme.highlightColor : Theme.rgba(Theme.primaryColor, 0.2)
                    }

                    Label {
                        id: chipLabel
                        anchors.centerIn: parent
                        text: appWindow.folderLabel(modelData.key, modelData.key) + " (" + modelData.count + ")"
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: chipItem.isActive ? Theme.highlightColor : Theme.primaryColor
                    }

                    onClicked: photoPickerPage.selectCategory(modelData.key)
                }
            }
        }
    }

    // === Thumbnail Grid View ===
    // Renders cropped asynchronous photo tiles with folder/oversize badges and load-more pagination.
    SilicaGridView {
        id: grid
        anchors {
            top: chipBar.bottom
            left: parent.left
            right: parent.right
            bottom: parent.bottom
        }
        clip: true
        cacheBuffer: 240
        cellWidth: Math.floor(width / photoPickerPage.columnCount)
        cellHeight: cellWidth
        model: photoPickerPage.images

        PullDownMenu {
            MenuItem {
                text: appWindow.tr("refresh")
                onClicked: photoPickerPage.loadImages(true)
            }
        }

        BusyIndicator {
            anchors.centerIn: parent
            size: BusyIndicatorSize.Large
            running: photoPickerPage.loading && photoPickerPage.images.length === 0
            visible: running
        }

        ViewPlaceholder {
            enabled: !photoPickerPage.loading && photoPickerPage.images.length === 0
            text: appWindow.tr("no_photos_found")
            hintText: appWindow.tr("no_photos_hint")
        }

        footer: Item {
            width: grid.width
            height: photoPickerPage.hasMore ? Theme.itemSizeLarge : Theme.paddingLarge

            Button {
                visible: photoPickerPage.hasMore
                anchors.centerIn: parent
                text: appWindow.tr("load_more_photos")
                onClicked: photoPickerPage.loadImages(false)
            }
        }

        delegate: BackgroundItem {
            id: tile
            width: grid.cellWidth
            height: grid.cellHeight

            property bool tooBig: !!(modelData && modelData.tooLarge)

            onClicked: {
                if (!modelData || !modelData.path) return
                if (tile.tooBig) {
                    photoPickerPage.showNotice(appWindow.trFmt("err_too_large", {
                        size: modelData.sizeText || "> 10 MB"
                    }))
                    return
                }
                photoPickerPage.fileSelected(modelData.path)
                pageStack.pop()
            }

            Rectangle {
                anchors.fill: parent
                anchors.margins: 2
                color: Theme.rgba(Theme.highlightDimmerColor, 0.35)
                clip: true

                Image {
                    anchors.fill: parent
                    source: (modelData && modelData.path) ? ("file://" + modelData.path) : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    sourceSize.width: 240
                    sourceSize.height: 240
                    opacity: tile.tooBig ? 0.45 : (tile.highlighted ? 0.75 : 1.0)
                }

                // Bottom info bar (folder + size / >10 MB badge)
                Rectangle {
                    anchors {
                        left: parent.left
                        right: parent.right
                        bottom: parent.bottom
                    }
                    height: Theme.fontSizeTiny + Theme.paddingSmall * 1.2
                    color: tile.tooBig ? Theme.rgba("#8b1e1e", 0.85) : Theme.rgba("#000000", 0.58)

                    Label {
                        anchors {
                            left: parent.left
                            right: parent.right
                            verticalCenter: parent.verticalCenter
                            leftMargin: 4
                            rightMargin: 4
                        }
                        text: tile.tooBig
                              ? (appWindow.tr("too_large_badge") + " • " + (modelData.sizeText || ""))
                              : appWindow.folderLabel(modelData.folderKey, modelData.folderLabel)
                        font.pixelSize: Theme.fontSizeTiny
                        color: "#ffffff"
                        truncationMode: TruncationMode.Fade
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
