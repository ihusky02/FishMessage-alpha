// harbour-tech-message.qml - Root ApplicationWindow orchestrating Sailfish messaging, deduplication, E2EE ingest, and updates.
import QtQuick 2.0
import Sailfish.Silica 1.0
import Sailfish.Messages 1.0
import org.nemomobile.commhistory 1.0
import org.nemomobile.messages.internal 1.0
import io.thp.pyotherside 1.5
import "i18n.js" as I18n
import "pages"
import "cover"

ApplicationWindow {
    id: appWindow

    // Immutable Tech Suite package identifier — DO NOT CHANGE across releases
    readonly property string techAppId: "tech.message.com.pl"
    property string appVersion: "0.2.2-alpha.5"
    property string uiLang: I18n.detectLang(Qt.locale().name)

    property var _deletedEventIds: ({})
    property var _dedupeQueue: []
    property bool _dedupeSweepNotify: false
    property int _dedupeSweepRemoved: 0
    property bool _dedupeBusy: false
    property string _lastOtpKey: ""
    property string _lastGroupEnvKey: ""
    property var _bulkSmsQueue: []
    property int _bulkSmsIdx: 0
    property int _bulkSmsSent: 0
    property int _bulkSmsTotal: 0
    property bool _bulkSmsRunning: false

    signal dedupeFinished(int removedCount, bool showNotification)
    signal secureGroupsChanged()
    signal bulkSmsFinished(int sentCount, int totalCount)

    property bool updateAvailable: false
    property string latestVersion: ""
    property string latestTag: ""
    property string latestNotes: ""
    property string latestDownloadUrl: ""
    property string latestSha256Url: ""
    property string latestHtmlUrl: "https://github.com/ihusky02/FishMessage/releases"
    property bool updateChecking: false
    property bool updateInstalling: false
    property string updateStatusText: ""
    property bool updateInstalledNeedsRestart: false

    property int totalUnread: 0
    property bool backendLoaded: false
    property var _pendingBackendCalls: []

    // === Localization & Error Formatting Helpers ===
    // Wraps i18n lookups and formats attachment validation errors returned by the Python backend.
    function tr(key) {
        return I18n.tr(uiLang, key)
    }

    function trFmt(key, params) {
        return I18n.trFmt(uiLang, key, params)
    }

    function folderLabel(folderKey, fallbackName) {
        return I18n.folderLabel(uiLang, folderKey, fallbackName)
    }

    function formatAttachmentError(info) {
        if (!info) return tr("attach_failed")
        if (info.errorCode === "not_found") return tr("err_not_found")
        if (info.errorCode === "empty_file") return tr("err_empty_file")
        if (info.errorCode === "too_large") {
            return trFmt("err_too_large", { size: info.sizeText || "> 10 MB" })
        }
        return info.error || tr("attach_failed")
    }

    // === User Runtime Override Loader ===
    // Detects hot-updated QML files under ~/.local/share and prefers them over system-installed pages.
    // Prefer auto-updated QML in ~/.local/share/harbour-tech-message/runtime/qml/ when installed
    property string _userRuntimeQml: "file://" + StandardPaths.genericData + "/harbour-tech-message/runtime/qml/"
    property bool useUserRuntime: false

    function pageUrl(relPath) {
        return useUserRuntime ? (_userRuntimeQml + relPath) : Qt.resolvedUrl(relPath)
    }

    // Zero-RAM check whether a user runtime override exists on disk
    Loader {
        id: runtimeProbe
        visible: false
        width: 0
        height: 0
        source: appWindow._userRuntimeQml + "RuntimeMarker.qml"
        onStatusChanged: {
            if (status === Loader.Ready) {
                appWindow.useUserRuntime = true
                if (item && item.runtimeVersion) {
                    appWindow.appVersion = item.runtimeVersion
                }
                source = "" // Immediately unload probe to save RAM
            } else if (status === Loader.Error) {
                appWindow.useUserRuntime = false
            }
        }
    }

    initialPage: Component { MainPage {} }
    cover: Component { CoverPage {} }
    allowedOrientations: defaultAllowedOrientations

    // === Native Telepathy & CommHistory Models ===
    // Connects to Sailfish OS commhistoryd for live thread tracking, unread counts, and SMS deduplication.
    // Native C++ Sailfish messaging engine (shared, low-RAM, live-synced with commhistoryd)
    TelepathyChannelManager {
        id: channelManager
        handlerName: "org.sailfishos.TechMessage"
    }

    CommGroupManager {
        id: groupManager
        useBackgroundThread: true
    }

    CommContactGroupModel {
        id: groupModel
        manager: groupManager

        onCountChanged: appWindow.recalcUnread()
        onContactGroupCreated: {
            appWindow.recalcUnread()
            if (group) {
                appWindow.enqueueDedupeGroup(group)
                appWindow.maybePublishOtpFromGroup(group)
                appWindow.maybeIngestGroupEnvelope(group)
            }
        }
        onContactGroupChanged: {
            appWindow.recalcUnread()
            if (group) {
                appWindow.enqueueDedupeGroup(group)
                appWindow.maybePublishOtpFromGroup(group)
                appWindow.maybeIngestGroupEnvelope(group)
            }
        }
        onContactGroupRemoved: appWindow.recalcUnread()
    }

    // Lightweight background model used strictly on demand to auto-clean carrier-retransmitted duplicate SMS
    CommConversationModel {
        id: bgDedupeModel
        useBackgroundThread: true
        limit: 50
        onModelReady: {
            if (contactGroup) {
                bgDedupeStepTimer.restart()
            }
        }
        onRowsInserted: {
            if (contactGroup) {
                bgDedupeStepTimer.restart()
            }
        }
    }

    // Lightweight invisible role reader for bgDedupeModel (destroyed when contactGroup === null)
    Item {
        visible: false
        width: 0
        height: 0
        Repeater {
            id: bgDedupeRepeater
            model: bgDedupeModel
            delegate: Item {
                property int evId: model.eventId
                property int evType: model.eventType
                property int evDir: model.direction
                property var evStart: model.startTime
                property string evRemote: model.remoteUid ? String(model.remoteUid) : ""
                property string evText: model.freeText ? String(model.freeText) : ""
                property bool evHasParts: !!(model.messageParts && model.messageParts.length > 0)
            }
        }
    }

    Timer {
        id: bgDedupeStepTimer
        interval: 120
        repeat: false
        onTriggered: appWindow._processCurrentDedupeGroup()
    }

    Timer {
        id: bgDedupeTimeoutTimer
        interval: 2500
        repeat: false
        onTriggered: {
            if (appWindow._dedupeBusy) {
                appWindow._processCurrentDedupeGroup()
            }
        }
    }

    Timer {
        id: startupDedupeTimer
        interval: 2500
        running: true
        repeat: false
        onTriggered: appWindow.runFullDedupe(false)
    }

    // Event-driven paced queue for bulk 1-to-1 SMS dispatch (0% CPU when idle; avoids saturating oFono/SIM queue)
    Timer {
        id: bulkSmsTimer
        interval: 180
        repeat: false
        onTriggered: appWindow._processNextBulkSms()
    }

    MmsHelper {
        id: mmsHelper
    }

    // === Unread Tracking, OTP Handoff & E2EE Auto-Ingest ===
    // Recomputes unread badges, forwards fresh OTP codes to Tech-Web, and ingests incoming FMG1 envelopes.
    function recalcUnread() {
        var sum = 0
        var c = groupModel.count
        for (var i = 0; i < c; i++) {
            var g = groupModel.at(i)
            if (g && g.unreadMessages > 0) {
                sum += g.unreadMessages
            }
        }
        totalUnread = sum
    }

    function maybePublishOtpFromGroup(group) {
        if (!group) return
        try {
            var txt = group.lastMessageText ? String(group.lastMessageText) : ""
            if (txt.length < 4) return
            var dt = group.lastModified
            if (!dt) return
            var ageMs = (new Date()).getTime() - (new Date(dt)).getTime()
            if (isNaN(ageMs) || ageMs < -10000 || ageMs > 90000) return
            var key = String(group.lastEventId || "") + "|" + String(txt.length)
            if (key === appWindow._lastOtpKey) return
            appWindow._lastOtpKey = key
            var sender = ""
            if (group.displayName && String(group.displayName).length > 0) {
                sender = String(group.displayName)
            } else if (group.remoteUids && group.remoteUids.length > 0) {
                sender = String(group.remoteUids[0])
            }
            appWindow.callBackend("publish_otp_handoff", [txt, sender], null)
        } catch (e) {}
    }

    function maybeIngestGroupEnvelope(group) {
        if (!group) return
        try {
            var txt = group.lastMessageText ? String(group.lastMessageText).trim() : ""
            if (txt.indexOf("FMG1:") !== 0) return
            var key = String(group.lastEventId || "") + "|" + txt.slice(0, 24)
            if (key === appWindow._lastGroupEnvKey) return
            appWindow._lastGroupEnvKey = key
            var sender = ""
            if (group.displayName && String(group.displayName).length > 0) {
                sender = String(group.displayName)
            } else if (group.remoteUids && group.remoteUids.length > 0) {
                sender = String(group.remoteUids[0])
            }
            appWindow.callBackend("ingest_secure_group_envelope", [txt, sender], function(res) {
                if (res && res.ok) {
                    appWindow.secureGroupsChanged()
                }
            })
        } catch (e) {}
    }

    // === SMS & MMS Dispatch Helpers ===
    // Normalizes numbers, resolves Telepathy accounts/SIM IMSI, and sends outgoing SMS and MMS messages.
    function normalizePhoneNumber(raw) {
        var s = String(raw || "").trim()
        if (s.length === 0) return ""
        // Strip spaces, dashes, parentheses, dots, NBSP from phone numbers while keeping leading '+'
        if (/^[\+\d\(\)\-\.\s\u00A0]+$/.test(s)) {
            var hasPlus = s.charAt(0) === "+"
            var digits = s.replace(/[^\d]/g, "")
            if (digits.length > 0) {
                return hasPlus ? ("+" + digits) : digits
            }
        }
        return s
    }

    function defaultLocalUid() {
        try {
            if (MessageUtils && MessageUtils.telepathyAccounts && MessageUtils.telepathyAccounts.ringAccountPath) {
                var rp = String(MessageUtils.telepathyAccounts.ringAccountPath)
                if (rp.indexOf("/ring/tel/") >= 0) return rp
            }
        } catch (e) {}
        try {
            var c = groupModel.count
            for (var i = 0; i < c; i++) {
                var cg = groupModel.at(i)
                if (cg && cg.groups && cg.groups.length > 0 && cg.groups[0].localUid) {
                    var lu = String(cg.groups[0].localUid)
                    if (lu.indexOf("/ring/tel/") >= 0) return lu
                }
            }
        } catch (e) {}
        return "/org/freedesktop/Telepathy/Account/ring/tel/ril_0"
    }

    function currentSimImsi() {
        try {
            if (MessageUtils && MessageUtils.simManager && MessageUtils.voiceModemPath) {
                var idx = MessageUtils.simManager.indexOfModem(MessageUtils.voiceModemPath)
                if (idx >= 0) {
                    var info = MessageUtils.simManager.modemSimModel.get(idx)
                    if (info && info.imsi) return info.imsi
                }
            }
        } catch (e) {}
        return ""
    }

    function sendSms(localUid, remoteUid, text, groupId) {
        var trimmed = (text || "").trim()
        var target = normalizePhoneNumber(remoteUid)
        if (trimmed.length === 0 || target.length === 0) return false
        var luid = (localUid && localUid.length > 0) ? localUid : defaultLocalUid()
        var gid = (groupId !== undefined && groupId !== null) ? parseInt(groupId, 10) : -1
        if (isNaN(gid)) gid = -1
        try {
            // Mirror Sailfish OS jolla-messages: createOutgoingMessageEvent ensures the thread exists
            // immediately in commhistory.db (visible in MainPage) and binds eventId to the sent SMS.
            groupManager.createOutgoingMessageEvent(gid, luid, target, trimmed, function(eventId) {
                try {
                    var ch = channelManager.getConversation(luid, target)
                    if (ch) {
                        ch.sendMessage(trimmed, eventId)
                    } else {
                        console.warn("Tech-Message sendSms: getConversation returned null for", luid, target)
                    }
                } catch (innerErr) {
                    console.warn("Tech-Message sendSms callback error:", innerErr)
                }
            })
            return true
        } catch (e) {
            console.warn("Tech-Message sendSms error:", e)
        }
        return false
    }

    // Deduplicates and normalizes recipient phone numbers in O(n) while preserving user order.
    function dedupeRecipients(rawList) {
        var out = []
        var seen = {}
        if (!rawList || !rawList.length) return out
        for (var i = 0; i < rawList.length; i++) {
            var norm = normalizePhoneNumber(rawList[i])
            if (norm.length === 0) continue
            var key = _normalizePhone(norm)
            if (key.length === 0 || seen[key]) continue
            seen[key] = true
            out.push(norm)
        }
        return out
    }

    // Dispatches the same SMS individually (1-to-1) to multiple recipients without creating any group.
    // Each recipient receives an independent SMS and appears as a separate 1-to-1 thread in MainPage.
    function sendBulkSms(recipients, text) {
        var trimmed = (text || "").trim()
        var targets = dedupeRecipients(recipients)
        if (trimmed.length === 0 || targets.length === 0) return 0

        var luid = defaultLocalUid()
        if (!_bulkSmsRunning) {
            _bulkSmsQueue = []
            _bulkSmsIdx = 0
            _bulkSmsSent = 0
            _bulkSmsTotal = 0
        }
        for (var i = 0; i < targets.length; i++) {
            _bulkSmsQueue.push({
                "localUid": luid,
                "remoteUid": targets[i],
                "text": trimmed
            })
        }
        _bulkSmsTotal += targets.length
        if (!_bulkSmsRunning) {
            _bulkSmsRunning = true
            _processNextBulkSms()
        }
        return targets.length
    }

    function _processNextBulkSms() {
        if (_bulkSmsIdx >= _bulkSmsQueue.length) {
            var sent = _bulkSmsSent
            var total = _bulkSmsTotal
            _bulkSmsQueue = []
            _bulkSmsIdx = 0
            _bulkSmsRunning = false
            _bulkSmsSent = 0
            _bulkSmsTotal = 0
            bulkSmsFinished(sent, total)
            return
        }
        var item = _bulkSmsQueue[_bulkSmsIdx]
        _bulkSmsQueue[_bulkSmsIdx] = null
        _bulkSmsIdx += 1
        if (item && sendSms(item.localUid, item.remoteUid, item.text, -1)) {
            _bulkSmsSent += 1
        }
        if (_bulkSmsIdx < _bulkSmsQueue.length) {
            bulkSmsTimer.restart()
        } else {
            var doneSent = _bulkSmsSent
            var doneTotal = _bulkSmsTotal
            _bulkSmsQueue = []
            _bulkSmsIdx = 0
            _bulkSmsRunning = false
            _bulkSmsSent = 0
            _bulkSmsTotal = 0
            bulkSmsFinished(doneSent, doneTotal)
        }
    }

    function sendMms(remoteUids, filePath, text) {
        var recipients = Array.isArray(remoteUids) ? remoteUids : [String(remoteUids || "").trim()]
        recipients = recipients.filter(function(r) { return r && r.length > 0 })
        if (recipients.length === 0) return false

        var parts = []
        var cleanPath = String(filePath || "")
        if (cleanPath.indexOf("file://") === 0) cleanPath = cleanPath.slice(7)
        if (cleanPath.length > 0) {
            parts.push({ "contentId": "1", "path": cleanPath })
        }
        var trimmed = (text || "").trim()
        if (trimmed.length > 0) {
            parts.push({ "contentId": "2", "contentType": "text/plain", "freeText": trimmed })
        }
        if (parts.length === 0) return false

        var imsi = currentSimImsi()
        try {
            if (imsi.length > 0) {
                mmsHelper.sendMessage(imsi, recipients, [], [], "", parts)
            } else {
                mmsHelper.sendMessage(recipients, [], [], "", parts)
            }
            return true
        } catch (e) {
            console.warn("Tech-Message sendMms error:", e)
            return false
        }
    }

    // === Lazy PyOtherSide Backend & Auto-Updater ===
    // Loads techmessage_backend.py on demand to keep startup RAM low and handle GitHub update events.
    // Lazy Python helper: stays unloaded (0 KB Python RAM) until archive/attachment/update is actually used
    Python {
        id: py
        property bool initialized: false

        function ensureLoaded(callback) {
            if (appWindow.backendLoaded) {
                if (callback) callback()
                return
            }
            if (callback) appWindow._pendingBackendCalls.push(callback)
            if (initialized) return
            initialized = true

            var userPy = StandardPaths.genericData + "/harbour-tech-message/runtime/python"
            addImportPath(userPy)
            var relUrl = Qt.resolvedUrl("../python").toString()
            var relPath = relUrl.indexOf("file://") === 0 ? relUrl.slice(7) : relUrl
            addImportPath(relPath)
            addImportPath("/usr/share/harbour-tech-message/python")

            setHandler("updateCheckFinished", function(res) {
                appWindow.updateChecking = false
                if (!res) return
                if (res.currentVersion) appWindow.appVersion = res.currentVersion
                appWindow.updateAvailable = !!res.hasUpdate
                appWindow.latestVersion = res.latestVersion || appWindow.appVersion
                appWindow.latestTag = res.tag || ""
                appWindow.latestNotes = res.notes || ""
                appWindow.latestDownloadUrl = res.downloadUrl || ""
                appWindow.latestSha256Url = res.sha256Url || ""
                if (res.htmlUrl) appWindow.latestHtmlUrl = res.htmlUrl
                if (!res.ok) {
                    appWindow.updateStatusText = appWindow.trFmt("update_check_failed", {
                        err: res.error || appWindow.tr("network_error")
                    })
                } else if (res.hasUpdate) {
                    appWindow.updateStatusText = appWindow.trFmt("new_version_available", {
                        ver: res.latestVersion
                    })
                } else {
                    appWindow.updateStatusText = appWindow.trFmt("up_to_date", {
                        ver: appWindow.appVersion
                    })
                }
            })

            setHandler("updateInstallProgress", function(p) {
                if (!p) return
                if (p.stageKey === "downloading") appWindow.updateStatusText = appWindow.tr("stage_downloading")
                else if (p.stageKey === "verifying") appWindow.updateStatusText = appWindow.tr("stage_verifying")
                else if (p.stageKey === "extracting") appWindow.updateStatusText = appWindow.tr("stage_extracting")
                else if (p.stage) appWindow.updateStatusText = p.stage
            })

            setHandler("updateInstallFinished", function(res) {
                appWindow.updateInstalling = false
                if (res && res.ok) {
                    appWindow.appVersion = res.installedVersion || appWindow.latestVersion
                    appWindow.updateAvailable = false
                    appWindow.updateInstalledNeedsRestart = true
                    appWindow.updateStatusText = appWindow.trFmt("updated_restart", {
                        ver: appWindow.appVersion
                    })
                } else {
                    appWindow.updateStatusText = appWindow.trFmt("update_failed", {
                        err: (res && res.error) ? res.error : appWindow.tr("unknown_error")
                    })
                }
            })

            importModule("techmessage_backend", function() {
                appWindow.backendLoaded = true
                call("techmessage_backend.get_current_version", [], function(v) {
                    if (v) appWindow.appVersion = v
                })
                // Fallback locale sync from /etc/locale.conf if Qt.locale() reports C/en
                call("techmessage_backend.get_system_language", [], function(sysLang) {
                    if (sysLang && appWindow.uiLang === "en" && sysLang !== "en") {
                        appWindow.uiLang = I18n.detectLang(sysLang)
                    }
                })
                var queue = appWindow._pendingBackendCalls.slice()
                appWindow._pendingBackendCalls = []
                for (var i = 0; i < queue.length; i++) {
                    queue[i]()
                }
            })
        }

        onError: {
            appWindow.updateChecking = false
            appWindow.updateInstalling = false
            appWindow.updateStatusText = appWindow.trFmt("helper_error", { err: traceback })
        }
    }

    function callBackend(fn, args, cb) {
        py.ensureLoaded(function() {
            py.call("techmessage_backend." + fn, args || [], cb || function() {})
        })
    }

    function checkForUpdates(force) {
        if (updateChecking || updateInstalling) return
        if (force) {
            updateChecking = true
            updateStatusText = tr("checking_updates")
        }
        callBackend("check_update", [!!force])
    }

    function installLatestUpdate() {
        if (updateInstalling || !latestDownloadUrl) return
        updateInstalling = true
        updateStatusText = tr("starting_download")
        callBackend("install_update", [latestDownloadUrl, latestSha256Url, latestVersion])
    }

    function openConversation(contactGroup, title, localUid, remoteUid) {
        pageStack.push(pageUrl("pages/ConversationPage.qml"), {
            "contactGroup": contactGroup,
            "conversationTitle": title,
            "localUid": localUid,
            "remoteUid": remoteUid
        })
    }

    // === Inbound SMS Deduplication Engine ===
    // Queues conversation groups and deletes carrier-retransmitted duplicate SMS entries via libcommhistory.
    function _normalizePhone(num) {
        var s = String(num || "").trim()
        if (s.length === 0) return ""
        // Keep alphanumeric sender IDs (e.g. "Apple", "VeloBank") lowercased as-is
        if (/[a-zA-Z]/.test(s)) return s.toLowerCase()
        var digits = s.replace(/[^\d+]/g, "")
        if (digits.indexOf("00") === 0) digits = "+" + digits.slice(2)
        return digits
    }

    // Native libcommhistory SMS deduplicator:
    // Removes carrier-retransmitted inbound SMS duplicates (same SMSC startTime within 2s, or
    // identical long >=40-char inbound SMS repeated within 10 minutes) while keeping the earliest copy.
    function dedupeBgRepeaterEvents() {
        var total = bgDedupeRepeater.count
        if (total < 2) return 0

        var inboundSms = []
        for (var i = 0; i < total; i++) {
            var it = bgDedupeRepeater.itemAt(i)
            if (!it) continue
            var eid = it.evId || 0
            if (eid <= 0 || _deletedEventIds[String(eid)]) continue
            if (it.evType !== CommHistory.SMSEvent) continue
            if (it.evDir !== CommHistory.Inbound) continue
            if (it.evHasParts) continue
            var txt = String(it.evText || "")
            if (txt.trim().length === 0) continue
            var stSec = 0
            try {
                if (it.evStart && it.evStart.getTime) {
                    stSec = Math.floor(it.evStart.getTime() / 1000)
                }
            } catch (e3) {}
            inboundSms.push({
                id: eid,
                remote: _normalizePhone(it.evRemote),
                text: txt,
                trimmedLen: txt.trim().length,
                startSec: stSec
            })
        }

        if (inboundSms.length < 2) return 0

        // Sort oldest-first by event ID so we always keep the original first message
        inboundSms.sort(function(a, b) { return a.id - b.id })

        var keptByKey = {}
        var toDelete = []
        for (var j = 0; j < inboundSms.length; j++) {
            var cur = inboundSms[j]
            var key = cur.remote + "\n" + cur.text
            var prevList = keptByKey[key]
            var isDup = false
            if (prevList) {
                for (var k = prevList.length - 1; k >= 0; k--) {
                    var prev = prevList[k]
                    var diffSec = Math.abs(cur.startSec - prev.startSec)
                    // Rule A: exact SMSC retransmission (same startTime within <= 2s)
                    if (diffSec <= 2) {
                        isDup = true
                        break
                    }
                    // Rule B: automated gateway retry burst (identical >=40-char SMS repeated within 10 min)
                    var burstDiffSec = Math.abs(cur.startSec - (prev.lastSeenSec !== undefined ? prev.lastSeenSec : prev.startSec))
                    if (cur.trimmedLen >= 40 && burstDiffSec <= 600) {
                        prev.lastSeenSec = cur.startSec
                        isDup = true
                        break
                    }
                }
            }
            if (isDup) {
                toDelete.push(cur.id)
            } else {
                if (!prevList) keptByKey[key] = [cur]
                else prevList.push(cur)
            }
        }

        var removed = 0
        for (var d = 0; d < toDelete.length; d++) {
            var delId = toDelete[d]
            _deletedEventIds[String(delId)] = true
            try {
                bgDedupeModel.deleteEvent(delId)
                removed++
            } catch (e4) {
                console.warn("Tech-Message dedupe deleteEvent failed:", delId, e4)
            }
        }
        return removed
    }

    function enqueueDedupeGroup(cg) {
        if (!cg) return
        if (_dedupeQueue.indexOf(cg) >= 0) return
        _dedupeQueue.push(cg)
        if (!_dedupeBusy) {
            _startNextDedupeGroup()
        }
    }

    function runFullDedupe(showNotification) {
        _dedupeSweepNotify = _dedupeSweepNotify || !!showNotification
        var c = groupModel.count
        if (c === 0) {
            if (_dedupeSweepNotify) {
                var notify = _dedupeSweepNotify
                _dedupeSweepNotify = false
                dedupeFinished(0, notify)
            }
            return
        }
        for (var i = 0; i < c; i++) {
            var cg = groupModel.at(i)
            if (cg && _dedupeQueue.indexOf(cg) < 0) {
                _dedupeQueue.push(cg)
            }
        }
        if (!_dedupeBusy) {
            _dedupeSweepRemoved = 0
            _startNextDedupeGroup()
        }
    }

    function _startNextDedupeGroup() {
        bgDedupeStepTimer.stop()
        bgDedupeTimeoutTimer.stop()
        if (_dedupeQueue.length === 0) {
            _dedupeBusy = false
            bgDedupeModel.contactGroup = null
            if (_dedupeSweepNotify || _dedupeSweepRemoved > 0) {
                var totalRemoved = _dedupeSweepRemoved
                var shouldNotify = _dedupeSweepNotify
                _dedupeSweepRemoved = 0
                _dedupeSweepNotify = false
                dedupeFinished(totalRemoved, shouldNotify)
            }
            return
        }
        _dedupeBusy = true
        var nextGroup = _dedupeQueue.shift()
        bgDedupeModel.contactGroup = null
        bgDedupeModel.contactGroup = nextGroup
        bgDedupeTimeoutTimer.restart()
    }

    function _processCurrentDedupeGroup() {
        bgDedupeStepTimer.stop()
        bgDedupeTimeoutTimer.stop()
        if (bgDedupeModel.contactGroup) {
            var n = dedupeBgRepeaterEvents()
            _dedupeSweepRemoved += n
        }
        bgDedupeModel.contactGroup = null
        _startNextDedupeGroup()
    }

    // === Date Formatting & Startup Update Check ===
    // Formats timestamps for thread lists/detail views and triggers a gentle daily update check on launch.
    function formatShortTime(dt) {
        if (!dt) return ""
        try {
            var now = new Date()
            if (dt.toDateString() === now.toDateString()) {
                return Qt.formatTime(dt, "hh:mm")
            }
            return Qt.formatDate(dt, "dd.MM.yyyy")
        } catch (e) {
            return ""
        }
    }

    function formatFullTime(dt) {
        if (!dt) return ""
        try {
            return Qt.formatDateTime(dt, "yyyy-MM-dd hh:mm")
        } catch (e) {
            return ""
        }
    }

    // Gentle once-per-day update check 6 seconds after launch (skipped if checked within 24h)
    Timer {
        interval: 6000
        running: true
        repeat: false
        onTriggered: appWindow.checkForUpdates(false)
    }
}
