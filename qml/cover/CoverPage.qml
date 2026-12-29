// CoverPage.qml - Sailfish OS active cover displaying Tech-Message unread counts and update status.
import QtQuick 2.0
import Sailfish.Silica 1.0

CoverBackground {
    id: coverPage

    // === Cover Status Summary ===
    // Displays the app icon, title, unread or thread counter, and an optional update notice.
    Column {
        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            topMargin: Theme.paddingLarge * 1.4
            leftMargin: Theme.paddingMedium
            rightMargin: Theme.paddingMedium
        }
        spacing: Theme.paddingSmall

        Image {
            anchors.horizontalCenter: parent.horizontalCenter
            source: "image://theme/icon-m-message"
            width: Theme.iconSizeLarge
            height: Theme.iconSizeLarge
            sourceSize.width: Theme.iconSizeLarge
            sourceSize.height: Theme.iconSizeLarge
        }

        Label {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: "Tech-Message"
            font.pixelSize: Theme.fontSizeMedium
            color: Theme.highlightColor
            truncationMode: TruncationMode.Fade
        }

        Label {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: appWindow.totalUnread > 0
                  ? appWindow.trFmt("cover_unread", { count: appWindow.totalUnread })
                  : appWindow.trFmt("cover_threads", { count: groupModel.count })
            font.pixelSize: Theme.fontSizeSmall
            color: appWindow.totalUnread > 0 ? Theme.primaryColor : Theme.secondaryColor
        }

        Label {
            visible: appWindow.updateAvailable
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: appWindow.trFmt("cover_update", { ver: appWindow.latestVersion })
            font.pixelSize: Theme.fontSizeExtraSmall
            color: Theme.highlightColor
        }
    }

    // === Cover Quick Actions ===
    // Provides a cover action button to launch directly into composing a new message.
    CoverActionList {
        CoverAction {
            iconSource: "image://theme/icon-cover-new"
            onTriggered: {
                appWindow.activate()
                pageStack.push(appWindow.pageUrl("pages/NewMessagePage.qml"))
            }
        }
    }
}
