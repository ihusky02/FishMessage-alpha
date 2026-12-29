// SecureGroupsPage.qml - Management hub for listing, creating, and joining end-to-end encrypted groups.
import QtQuick 2.0
import Sailfish.Silica 1.0
import org.nemomobile.contacts 1.0

Page {
    id: sgListPage

    // === Group List State & Contact Picker ===
    // Manages active secure groups, draft member chips, and system contact search during group creation.
    property var groups: []
    property bool showCreatePanel: false
    property bool showJoinPanel: false
    property var draftMembers: []
    property string transportChoice: "sms"
    property string bannerText: ""

    PeopleModel {
        id: contactPickerModel
        requiredProperty: PeopleModel.PhoneNumberRequired
        filterPattern: memberSearchField.text
    }

    Timer {
        id: bannerTimer
        interval: 3500
        onTriggered: sgListPage.bannerText = ""
    }

    // === Group Creation & Invite Join Helpers ===
    // Calls backend APIs to reload groups, build member lists, create groups, or import FMG1-INV tokens.
    function showToast(msg) {
        bannerText = msg
        bannerTimer.restart()
    }

    function reloadGroups() {
        appWindow.callBackend("list_secure_groups", [], function(res) {
            if (res) sgListPage.groups = res
        })
    }

    function addDraftMember(name, phone) {
        var clean = appWindow.normalizePhoneNumber(phone)
        if (!clean || clean.length === 0) return
        var arr = draftMembers.slice()
        for (var i = 0; i < arr.length; i++) {
            if (arr[i].phone === clean) return
        }
        arr.push({ "name": (name && name.length > 0) ? name : clean, "phone": clean })
        draftMembers = arr
        memberSearchField.text = ""
    }

    function removeDraftMember(idx) {
        var arr = draftMembers.slice()
        if (idx >= 0 && idx < arr.length) {
            arr.splice(idx, 1)
            draftMembers = arr
        }
    }

    function createGroupNow() {
        var gname = groupNameField.text.trim()
        if (gname.length === 0) {
            showToast(appWindow.tr("sg_err_name"))
            return
        }
        // If user typed a phone directly without tapping +, include it too
        var pendingNum = appWindow.normalizePhoneNumber(memberSearchField.text)
        if (pendingNum.length >= 3 && /^[\+\d]+$/.test(pendingNum)) {
            addDraftMember(pendingNum, pendingNum)
        }
        appWindow.callBackend("create_secure_group", [gname, JSON.stringify(draftMembers), transportChoice], function(res) {
            if (res && res.ok && res.group) {
                groupNameField.text = ""
                memberSearchField.text = ""
                draftMembers = []
                showCreatePanel = false
                reloadGroups()
                appWindow.secureGroupsChanged()
                pageStack.push(appWindow.pageUrl("pages/SecureGroupChatPage.qml"), {
                    "groupId": res.group.id,
                    "groupName": res.group.name
                })
            } else {
                showToast((res && res.error) ? res.error : appWindow.tr("sg_err_create"))
            }
        })
    }

    function joinGroupNow() {
        var tok = inviteField.text.trim()
        if (tok.length === 0) return
        appWindow.callBackend("join_secure_group_invite", [tok], function(res) {
            if (res && res.ok && res.group) {
                inviteField.text = ""
                showJoinPanel = false
                reloadGroups()
                appWindow.secureGroupsChanged()
                showToast(appWindow.trFmt("sg_joined_toast", { name: res.group.name }))
            } else {
                showToast((res && res.error) ? res.error : appWindow.tr("sg_err_invite"))
            }
        })
    }

    Connections {
        target: appWindow
        onSecureGroupsChanged: sgListPage.reloadGroups()
    }

    Component.onCompleted: reloadGroups()
    onStatusChanged: {
        if (status === PageStatus.Active) reloadGroups()
    }

    // === Groups Hub UI & Inline Create/Join Panels ===
    // Renders collapsible create/join forms, security notes, and clickable cards for each encrypted group.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: mainCol.height + Theme.paddingLarge * 2

        PullDownMenu {
            MenuItem {
                text: sgListPage.showJoinPanel ? appWindow.tr("sg_hide_join") : appWindow.tr("sg_join_invite")
                onClicked: {
                    sgListPage.showCreatePanel = false
                    sgListPage.showJoinPanel = !sgListPage.showJoinPanel
                }
            }
            MenuItem {
                text: sgListPage.showCreatePanel ? appWindow.tr("sg_hide_create") : appWindow.tr("sg_new_group")
                onClicked: {
                    sgListPage.showJoinPanel = false
                    sgListPage.showCreatePanel = !sgListPage.showCreatePanel
                }
            }
        }

        Column {
            id: mainCol
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("sg_title")
                description: sgListPage.bannerText.length > 0
                             ? sgListPage.bannerText
                             : appWindow.tr("sg_subtitle")
            }

            // Join via FMG1-INV invite token panel
            Column {
                visible: sgListPage.showJoinPanel
                width: parent.width
                spacing: Theme.paddingSmall

                SectionHeader {
                    text: appWindow.tr("sg_join_invite")
                }

                TextArea {
                    id: inviteField
                    width: parent.width
                    placeholderText: "FMG1-INV:..."
                    label: appWindow.tr("sg_invite_placeholder")
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    enabled: inviteField.text.trim().length > 10
                    text: appWindow.tr("sg_join_btn")
                    onClicked: sgListPage.joinGroupNow()
                }
            }

            // Create new E2EE group panel
            Column {
                visible: sgListPage.showCreatePanel
                width: parent.width
                spacing: Theme.paddingSmall

                SectionHeader {
                    text: appWindow.tr("sg_new_group")
                }

                TextField {
                    id: groupNameField
                    width: parent.width
                    label: appWindow.tr("sg_name_label")
                    placeholderText: appWindow.tr("sg_name_placeholder")
                    EnterKey.iconSource: "image://theme/icon-m-enter-next"
                    EnterKey.onClicked: memberSearchField.forceActiveFocus()
                }

                ComboBox {
                    label: appWindow.tr("sg_transport_label")
                    currentIndex: sgListPage.transportChoice === "local" ? 1 : 0
                    menu: ContextMenu {
                        MenuItem {
                            text: appWindow.tr("sg_transport_sms")
                            onClicked: sgListPage.transportChoice = "sms"
                        }
                        MenuItem {
                            text: appWindow.tr("sg_transport_local")
                            onClicked: sgListPage.transportChoice = "local"
                        }
                    }
                }

                TextField {
                    id: memberSearchField
                    width: parent.width
                    label: appWindow.tr("sg_add_member_label")
                    placeholderText: appWindow.tr("recipient_placeholder")
                    EnterKey.iconSource: "image://theme/icon-m-add"
                    EnterKey.onClicked: {
                        if (text.trim().length > 0) {
                            sgListPage.addDraftMember(text.trim(), text.trim())
                        }
                    }
                }

                // Selected members chips
                Flow {
                    visible: sgListPage.draftMembers.length > 0
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    spacing: Theme.paddingSmall

                    Repeater {
                        model: sgListPage.draftMembers
                        delegate: BackgroundItem {
                            width: chipLbl.implicitWidth + Theme.paddingLarge
                            height: Theme.itemSizeExtraSmall * 0.72
                            onClicked: sgListPage.removeDraftMember(index)

                            Rectangle {
                                anchors.fill: parent
                                radius: height / 2
                                color: Theme.rgba(Theme.highlightBackgroundColor, 0.25)
                                border.width: 1
                                border.color: Theme.highlightColor
                                Label {
                                    id: chipLbl
                                    anchors.centerIn: parent
                                    text: (modelData.name || modelData.phone) + " ✕"
                                    font.pixelSize: Theme.fontSizeExtraSmall
                                    color: Theme.primaryColor
                                }
                            }
                        }
                    }
                }

                // Matching contacts quick-pick list (up to 5 results when searching)
                Column {
                    visible: memberSearchField.text.trim().length > 0
                    width: parent.width

                    Repeater {
                        model: memberSearchField.text.trim().length > 0 ? contactPickerModel : null
                        delegate: BackgroundItem {
                            visible: index < 5 && phoneStr.length > 0
                            width: parent.width
                            height: visible ? Theme.itemSizeSmall : 0
                            property string phoneStr: (model.person && model.person.phoneDetails && model.person.phoneDetails.length > 0)
                                                      ? model.person.phoneDetails[0].number
                                                      : ""
                            onClicked: sgListPage.addDraftMember(model.displayLabel || phoneStr, phoneStr)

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
                                    text: "+ " + (model.displayLabel || phoneStr)
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.highlightColor
                                    truncationMode: TruncationMode.Fade
                                }
                                Label {
                                    width: parent.width
                                    text: phoneStr
                                    font.pixelSize: Theme.fontSizeExtraSmall
                                    color: Theme.secondaryColor
                                }
                            }
                        }
                    }
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: appWindow.tr("sg_create_btn")
                    onClicked: sgListPage.createGroupNow()
                }
            }

            // Security architecture banner
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("sg_crypto_note")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            // Empty placeholder
            Label {
                visible: sgListPage.groups.length === 0 && !sgListPage.showCreatePanel && !sgListPage.showJoinPanel
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                topPadding: Theme.paddingLarge
                horizontalAlignment: Text.AlignHCenter
                text: appWindow.tr("sg_empty_hint")
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.secondaryHighlightColor
                wrapMode: Text.Wrap
            }

            // Active Secure Groups list
            Repeater {
                model: sgListPage.groups
                delegate: BackgroundItem {
                    width: parent.width
                    height: Theme.itemSizeLarge
                    onClicked: {
                        pageStack.push(appWindow.pageUrl("pages/SecureGroupChatPage.qml"), {
                            "groupId": modelData.id,
                            "groupName": modelData.name
                        })
                    }

                    Row {
                        anchors {
                            fill: parent
                            leftMargin: Theme.horizontalPageMargin
                            rightMargin: Theme.horizontalPageMargin
                        }
                        spacing: Theme.paddingMedium

                        Rectangle {
                            width: Theme.iconSizeMedium
                            height: Theme.iconSizeMedium
                            radius: width / 2
                            anchors.verticalCenter: parent.verticalCenter
                            color: Theme.rgba("#1de9b6", 0.22)
                            border.width: 1
                            border.color: Theme.rgba("#1de9b6", 0.6)

                            Label {
                                anchors.centerIn: parent
                                text: "🔒"
                                font.pixelSize: Theme.fontSizeSmall
                            }
                        }

                        Column {
                            width: parent.width - Theme.iconSizeMedium - Theme.paddingMedium
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Row {
                                width: parent.width
                                Label {
                                    width: parent.width - epLbl.width
                                    text: modelData.name || modelData.id
                                    font.pixelSize: Theme.fontSizeMedium
                                    font.bold: true
                                    color: Theme.primaryColor
                                    truncationMode: TruncationMode.Fade
                                }
                                Label {
                                    id: epLbl
                                    text: "E" + (modelData.epoch || 1) + " • " + (modelData.memberCount || 0)
                                    font.pixelSize: Theme.fontSizeExtraSmall
                                    color: "#1de9b6"
                                }
                            }

                            Label {
                                width: parent.width
                                text: (modelData.lastText && modelData.lastText.length > 0)
                                      ? ((modelData.lastSender ? (modelData.lastSender + ": ") : "") + modelData.lastText)
                                      : ("FP: " + (modelData.fingerprint || ""))
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.secondaryColor
                                truncationMode: TruncationMode.Fade
                            }
                        }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
