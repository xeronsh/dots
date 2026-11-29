import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Notifications
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins
import "lunar.js" as Lunar

PluginComponent {
    id: root

    // ==================== PERSISTED SETTINGS (REACTIVE + DISK SYNC) ====================
    function settingVal(key, fallback) {
        if (pluginData && pluginData[key] !== undefined && pluginData[key] !== null) {
            return pluginData[key]
        }
        return fallback
    }

    function settingBool(key, fallback) {
        return Boolean(settingVal(key, fallback))
    }

    function saveSetting(key, val) {
        const pid = root.pluginId || "qqMusicIsland"
        const next = Object.assign({}, root.pluginData || {})
        next[key] = val
        root.pluginData = next
        if (root.pluginService && root.pluginService.savePluginData) {
            root.pluginService.savePluginData(pid, key, val)
        } else if (typeof PluginService !== "undefined" && PluginService.savePluginData) {
            PluginService.savePluginData(pid, key, val)
        } else if (typeof SettingsData !== "undefined" && SettingsData.setPluginSetting) {
            SettingsData.setPluginSetting(pid, key, val)
        }
    }

    function toggleSetting(key, fallback) {
        saveSetting(key, !settingBool(key, fallback))
    }

    readonly property bool showClock: settingBool("showClock", true)
    readonly property bool showTicker: settingBool("showTicker", true)
    readonly property bool showMusic: settingBool("showMusic", true)
    readonly property bool showLyrics: settingBool("showLyrics", true)
    readonly property bool showVisualizer: settingBool("showVisualizer", true)
    readonly property bool kairosAlertNotify: settingBool("kairosAlertNotify", true)
    readonly property bool islandNotifications: settingBool("islandNotifications", true)
    readonly property bool islandSound: settingBool("islandSound", true)

    readonly property bool screenIsOffOrLocked: (typeof IdleService !== "undefined")
        && (Boolean(IdleService.monitorsOff) || Boolean(IdleService.isShellLocked))

    onScreenIsOffOrLockedChanged: syncAudioMuteForScreenState()

    function syncAudioMuteForScreenState() {
        if (typeof AudioService !== "undefined" && AudioService.notificationsAudioMuted !== undefined) {
            AudioService.notificationsAudioMuted = root.screenIsOffOrLocked
        }
    }

    function playIslandSound(kind, suppressSound) {
        if (!root.islandSound || suppressSound) return
        if (root.screenIsOffOrLocked) return
        if (typeof SessionData !== "undefined" && SessionData.doNotDisturb) return
        const rdir = Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
        const isUrgent = (kind === "up" || kind === "down")
        const wavPath = rdir + (isUrgent ? "/island-alert.wav" : "/island-notify.wav")
        // Hardware-level double-guard: verify backlight bl_power == 0 && actual_brightness > 0 before playing via PipeWire
        const cmd = "for b in /sys/class/backlight/*; do "
            + "[ -r \"$b/bl_power\" ] && [ \"$(cat \"$b/bl_power\" 2>/dev/null)\" != \"0\" ] && exit 0; "
            + "[ -r \"$b/actual_brightness\" ] && [ \"$(cat \"$b/actual_brightness\" 2>/dev/null)\" = \"0\" ] && exit 0; "
            + "done; "
            + "[ -r \"$1\" ] && exec pw-play --volume 0.72 \"$1\""
        Quickshell.execDetached(["sh", "-c", cmd, "_", wavPath])
    }

    onKairosAlertNotifyChanged: {
        if (!kairosAlertNotify && (alertKind === "up" || alertKind === "down")) {
            dismissAllAlerts()
        }
    }

    onIslandNotificationsChanged: applyNotificationRouting()

    function applyNotificationRouting() {
        if (typeof NotificationService !== "undefined" && NotificationService.disablePopups) {
            NotificationService.disablePopups(root.islandNotifications)
        }
    }

    readonly property var tickerSymbols: {
        const raw = settingVal("tickerSymbols", ["BTCUSDT", "ETHUSDT"])
        if (Array.isArray(raw)) {
            const out = []
            for (let i = 0; i < raw.length; i++) {
                const s = normalizeSymbol(raw[i])
                if (s && out.indexOf(s) === -1 && out.length < 8) out.push(s)
            }
            return out
        }
        return ["BTCUSDT", "ETHUSDT"]
    }

    readonly property string workerConfigKey: JSON.stringify({
        symbols: tickerSymbols,
        tickerEnabled: showTicker,
        kairosEnabled: kairosAlertNotify || interactionActive
    })
    onWorkerConfigKeyChanged: Qt.callLater(pushWorkerConfig)

    function normalizeSymbol(raw) {
        if (!raw) return ""
        const s = String(raw).trim().toUpperCase().replace(/[^A-Z0-9]/g, "")
        if (!s) return ""
        if (s.endsWith("USDT") || s.endsWith("USDC")) return s
        return s + "USDT"
    }

    function shortSym(sym) {
        return String(sym || "").replace(/(USDT|USDC)$/, "")
    }

    // Full-precision price formatting (preserves exact exchange decimals, never truncates digits)
    function formatPrice(val, rawStr) {
        const n = Number(val)
        if (!Number.isFinite(n) || n <= 0) return "--"
        if (typeof rawStr === "string" && rawStr.length > 0 && /^\d+(\.\d+)?$/.test(rawStr.trim())) {
            const parts = rawStr.trim().split(".")
            const intFmt = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ",")
            if (parts.length === 1) return intFmt
            // Trim excess trailing zeros while keeping meaningful decimals (at least 1-2 for mid prices)
            let frac = parts[1].replace(/0+$/, "")
            if (n >= 1000 && frac.length > 1) frac = frac.slice(0, 1)
            else if (n >= 10 && frac.length > 2) frac = frac.slice(0, 2)
            else if (n >= 1 && frac.length > 3) frac = frac.slice(0, 3)
            else if (n < 1 && frac.length > 6) frac = frac.slice(0, 6)
            return frac.length > 0 ? (intFmt + "." + frac) : intFmt
        }
        if (n >= 1000) {
            const fixed = n.toFixed(1).split(".")
            const intFmt = fixed[0].replace(/\B(?=(\d{3})+(?!\d))/g, ",")
            return fixed[1] === "0" ? intFmt : (intFmt + "." + fixed[1])
        }
        if (n >= 10) return n.toFixed(2)
        if (n >= 1) return n.toFixed(3).replace(/0+$/, "").replace(/\.$/, "")
        if (n >= 0.01) return n.toFixed(4).replace(/0+$/, "").replace(/\.$/, "")
        const sig = Number(n.toPrecision(4))
        if (sig >= 0.00001) return sig.toFixed(6).replace(/0+$/, "").replace(/\.$/, "")
        return sig.toExponential(2)
    }

    function fmtMs(ms) {
        const sec = Math.max(0, Math.floor(Number(ms || 0) / 1000))
        const m = Math.floor(sec / 60)
        const s = sec % 60
        return (m < 10 ? "0" + m : String(m)) + ":" + (s < 10 ? "0" + s : String(s))
    }

    function toggleWatchSymbol(raw) {
        const sym = normalizeSymbol(raw)
        if (!sym) return
        const list = tickerSymbols.slice()
        const idx = list.indexOf(sym)
        if (idx >= 0) list.splice(idx, 1)
        else {
            if (list.length >= 8) return
            list.push(sym)
        }
        saveSetting("tickerSymbols", list)
    }

    function addWatchSymbol(raw) {
        const sym = normalizeSymbol(raw)
        if (!sym) return false
        const list = tickerSymbols.slice()
        if (list.indexOf(sym) >= 0) return true
        if (list.length >= 8) return false
        list.push(sym)
        saveSetting("tickerSymbols", list)
        return true
    }

    // ==================== PREEMPTIVE ISLAND DROP-DOWN NOTIFICATION CARD ====================
    property bool alertActive: false
    property bool alertHovered: false
    property string alertKind: "neutral"   // "up" | "down" | "notif" | "notice"
    property string alertSource: ""        // "market" | "system"
    property string alertApp: ""           // App / source label (e.g. "微信", "Telegram", "行情")
    property string alertSummary: ""       // Bold primary headline / sender
    property string alertBody: ""          // Clean 1-2 line body content
    property string alertTitle: ""         // Combined fallback
    property string alertDetail: ""
    property string alertBadgeText: ""     // Optional micro-badge ("紧急" / "上冲" / "下杀")
    property string alertActionLabel: ""   // Optional action button text
    property string alertTimeText: "刚刚"
    property string alertImage: ""         // Contact avatar / thumbnail URL
    property string alertIcon: "material:notifications"  // Theme icon name, image:path, or material:name
    property color alertCustomAccent: "transparent"
    property var alertWrapperRef: null
    property real alertRemainRatio: 1.0
    property int alertDurationMs: 10000
    property double alertEndMs: 0
    property double alertPausedLeftMs: 0
    property var alertQueue: []
    property var seenNotifIds: ({})
    property bool notifMonitorReady: false

    // ==================== RECENT MESSAGE HISTORY (LIVE + DMS PERSISTED HISTORY) ====================
    property var recentMessages: []        // [{ id, kind, source, category, app, summary, body, badge, image, icon, accent, tsMs }]
    property int unreadMessageCount: 0
    property string messageFilter: "all"   // "all" | "chat" | "market" | "other"
    property string expandedMsgId: ""
    property bool historySeeded: false

    function classifyMessageCategory(app, source) {
        if (source === "market") return "market"
        const low = String(app || "").toLowerCase()
        if (/行情|kairos/.test(low)) return "market"
        if (/wechat|微信|telegram|电报|\btg\b|discord|slack|qq(?!音乐)|mail|邮件/.test(low)) return "chat"
        return "other"
    }

    function formatHistoryTime(tsMs) {
        const ms = Number(tsMs || 0)
        if (!ms) return ""
        const now = root.nowDate || new Date()
        const d = new Date(ms)
        const diffSec = Math.floor((now.getTime() - ms) / 1000)
        if (diffSec < 60) return "刚刚"
        const hhmm = pad2(d.getHours()) + ":" + pad2(d.getMinutes())
        if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate()) {
            return hhmm
        }
        return pad2(d.getMonth() + 1) + "/" + pad2(d.getDate()) + " " + hhmm
    }

    function recordRecentMessage(entry, countUnread) {
        if (!entry || (!entry.summary && !entry.body)) return
        const id = String(entry.id || (String(entry.tsMs || Date.now()) + "_" + Math.random().toString(36).slice(2, 7)))
        const existing = root.recentMessages || []
        for (let i = 0; i < existing.length; i++) {
            if (existing[i].id === id) return
        }
        const rec = {
            id: id,
            kind: entry.kind || "notif",
            source: entry.source || "system",
            category: classifyMessageCategory(entry.app, entry.source),
            app: String(entry.app || "通知"),
            summary: String(entry.summary || entry.app || ""),
            body: String(entry.body || ""),
            badge: String(entry.badge || ""),
            image: String(entry.image || ""),
            icon: String(entry.icon || "material:notifications"),
            accent: String(entry.accent || "transparent"),
            tsMs: Number(entry.tsMs || Date.now())
        }
        const next = [rec].concat(existing)
        next.sort((a, b) => (b.tsMs || 0) - (a.tsMs || 0))
        root.recentMessages = next.slice(0, 60)
        if (countUnread && !(root.interactionActive && root.mainTab === 4)) {
            root.unreadMessageCount = Math.min(99, root.unreadMessageCount + 1)
        }
    }

    function removeRecentMessage(id) {
        root.recentMessages = (root.recentMessages || []).filter(m => m.id !== id)
    }

    function clearRecentMessages() {
        root.recentMessages = []
        root.unreadMessageCount = 0
        root.expandedMsgId = ""
    }

    function seedHistoryFromDMS() {
        if (root.historySeeded) return
        if (typeof NotificationService === "undefined") return
        const hist = NotificationService.historyList || []
        if (!Array.isArray(hist) || hist.length === 0) return
        root.historySeeded = true
        const seeded = []
        const seen = {}
        const cur = root.recentMessages || []
        for (let i = 0; i < cur.length; i++) {
            seen[cur[i].id] = true
            seeded.push(cur[i])
        }
        const limit = Math.min(40, hist.length)
        for (let i = 0; i < limit; i++) {
            const h = hist[i]
            if (!h) continue
            const app = String(h.appName || "系统通知").trim()
            const sum = String(h.summary || "").trim()
            const body = String(h.body || "").replace(/\s+/g, " ").trim()
            const summaryLine = sum || body || app
            const bodyLine = (sum && body && body !== sum) ? body : ""
            if (!summaryLine) continue
            const fullText = [app, summaryLine, bodyLine].filter(Boolean).join(" · ")
            const urg = Number(h.urgency !== undefined ? h.urgency : 1)
            const isCrit = (urg === 2)
            const kind = isCrit
                ? (fullText.indexOf("上冲") >= 0 ? "up" : "down")
                : (fullText.indexOf("上冲") >= 0 ? "up" : (fullText.indexOf("下杀") >= 0 ? "down" : "notif"))
            const imgSrc = (NotificationService.notificationImageSource)
                ? NotificationService.notificationImageSource(h.image || "", h.appIcon || "")
                : String(h.image || "")
            const fbIcon = (NotificationService.notificationFallbackIcon)
                ? NotificationService.notificationFallbackIcon(h.image || "", h.appIcon || "")
                : ""
            const vis = resolveAppVisual(app, h.appIcon || "", h.desktopEntry || "", imgSrc, fbIcon, kind)
            const id = "dms_" + String(h.id || (h.timestamp + "_" + i))
            if (seen[id]) continue
            seen[id] = true
            seeded.push({
                id: id,
                kind: kind,
                source: app === "行情" ? "market" : "system",
                category: classifyMessageCategory(app, app === "行情" ? "market" : "system"),
                app: app,
                summary: summaryLine,
                body: bodyLine,
                badge: isCrit ? (fullText.indexOf("上冲") >= 0 ? "上冲" : (app === "行情" ? "下杀" : "紧急")) : "",
                image: vis.image,
                icon: vis.icon,
                accent: vis.accent,
                tsMs: Number(h.timestamp || Date.now())
            })
        }
        seeded.sort((a, b) => (b.tsMs || 0) - (a.tsMs || 0))
        root.recentMessages = seeded.slice(0, 60)
    }

    readonly property var filteredRecentMessages: {
        const list = root.recentMessages || []
        if (root.messageFilter === "all") return list
        return list.filter(m => m.category === root.messageFilter)
    }

    readonly property bool alertIconIsVector: alertIcon.startsWith("material:")
    readonly property color alertAccentColor: {
        if (alertKind === "up") return "#30d158"
        if (alertKind === "down") return "#ff453a"
        if (alertCustomAccent.a > 0) return alertCustomAccent
        if (alertKind === "notif" || alertKind === "notice") return Theme.primary
        return Theme.surfaceText
    }

    onAlertHoveredChanged: {
        if (!alertActive) return
        if (alertHovered) {
            alertPausedLeftMs = Math.max(1200, alertEndMs - Date.now())
            alertCountdownTimer.stop()
        } else {
            alertEndMs = Date.now() + (alertPausedLeftMs > 0 ? alertPausedLeftMs : 3500)
            alertPausedLeftMs = 0
            alertCountdownTimer.restart()
        }
    }

    function resolveAppVisual(appName, appIcon, desktopEntry, displayImage, fallbackIconName, kind) {
        const home = Quickshell.env("HOME") || ""
        const low = (String(appName || "") + " " + String(desktopEntry || "") + " " + String(appIcon || "")).toLowerCase()
        let icon = ""
        let accent = "transparent"
        let img = String(displayImage || "")

        // Explicit well-known app icons + brand accents (covers notify-send -a "微信" / real apps alike)
        if (/wechat|微信/.test(low)) {
            icon = "wechat"
            accent = "#07c160"
        } else if (/telegram|电报|\btg\b/.test(low)) {
            icon = "org.telegram.desktop"
            accent = "#29a9eb"
        } else if (/kairos|行情/.test(low) || kind === "up" || kind === "down") {
            icon = home ? ("image:" + home + "/.local/share/icons/kairos-desk.png") : (kind === "up" ? "material:trending_up" : "material:trending_down")
            accent = kind === "up" ? "#30d158" : (kind === "down" ? "#ff453a" : "#f5a524")
        } else if (/qqmusic|qq音乐|qq 音乐/.test(low)) {
            icon = "qqmusic"
            accent = "#31c27c"
        } else if (/t3\s*code|t3code/.test(low)) {
            icon = home ? ("image:" + home + "/.local/share/icons/t3code.png") : "material:code"
            accent = "#8b5cf6"
        } else if (/chrome|chromium|浏览器/.test(low)) {
            icon = "google-chrome"
            accent = "#4285f4"
        } else if (/firefox|火狐/.test(low)) {
            icon = "firefox"
            accent = "#ff7139"
        } else if (/kitty|终端|terminal|alacritty/.test(low)) {
            icon = "kitty"
            accent = "#a78bfa"
        } else if (/flclash|clash|代理/.test(low)) {
            icon = "FlClash"
            accent = "#38bdf8"
        } else if (/vscode|visual studio code|\bcode\b/.test(low)) {
            icon = "vscode"
            accent = "#007acc"
        } else if (/discord/.test(low)) {
            icon = "discord"
            accent = "#5865f2"
        } else if (/slack/.test(low)) {
            icon = "slack"
            accent = "#e01e5a"
        } else if (/steam/.test(low)) {
            icon = "steam"
            accent = "#66c0f4"
        } else if (/mail|thunderbird|邮件/.test(low)) {
            icon = "material:mail"
            accent = "#60a5fa"
        } else if (/battery|power|电池|电源/.test(low)) {
            icon = "material:battery_alert"
            accent = "#f5a524"
        } else if (/network|wifi|nm-applet|网络/.test(low)) {
            icon = "material:wifi"
            accent = "#38bdf8"
        } else if (/bluetooth|蓝牙/.test(low)) {
            icon = "material:bluetooth"
            accent = "#60a5fa"
        } else if (/screenshot|grim|截图/.test(low)) {
            icon = "material:photo_camera"
            accent = "#a78bfa"
        } else if (/clipboard|剪贴板/.test(low)) {
            icon = "material:content_copy"
            accent = "#94a3b8"
        }

        // Prefer real notification-provided theme/file app icon if no explicit icon matched yet
        if (!icon && fallbackIconName && fallbackIconName.length > 0) {
            icon = String(fallbackIconName)
        }
        if (!icon && typeof NotificationService !== "undefined" && NotificationService.notificationAppIcon) {
            const fromSvc = NotificationService.notificationAppIcon(appIcon || "", desktopEntry || "")
            if (fromSvc) icon = String(fromSvc)
        }
        if (!icon && appName && typeof DesktopEntries !== "undefined" && DesktopEntries.heuristicLookup) {
            const entry = DesktopEntries.heuristicLookup(appName)
            if (entry && entry.icon) icon = String(entry.icon)
        }
        if (!icon) {
            if (kind === "up") icon = "material:trending_up"
            else if (kind === "down") icon = "material:trending_down"
            else icon = "material:notifications"
        }

        return { image: img, icon: icon, accent: accent }
    }

    function showAlertItem(item) {
        alertKind = item.kind || "notif"
        alertSource = item.source || "system"
        alertApp = String(item.app || "通知")
        alertTitle = String(item.title || "")
        alertSummary = String(item.summary || item.title || item.app || "")
        alertBody = String(item.body !== undefined ? item.body : (item.detail || ""))
        alertDetail = String(item.detail || "")
        alertBadgeText = String(item.badge || "")
        alertActionLabel = String(item.actionLabel || (alertSource === "market" ? "查看行情" : ""))
        alertTimeText = String(item.timeText || "刚刚")
        alertImage = String(item.image || "")
        alertIcon = String(item.icon || "material:notifications")
        alertCustomAccent = item.accent || "transparent"
        alertWrapperRef = item.wrapper || null
        alertHovered = false
        alertPausedLeftMs = 0
        alertDurationMs = Math.max(4000, item.durationMs || 8000)
        alertEndMs = Date.now() + alertDurationMs
        alertRemainRatio = 1.0
        alertActive = true
        alertCountdownTimer.restart()
        root.playIslandSound(alertKind, Boolean(item.suppressSound))
        if (item.sendDesktop && !root.islandNotifications && root.kairosAlertNotify) {
            const urg = (alertKind === "up" || alertKind === "down") ? "critical" : "normal"
            Quickshell.execDetached(["notify-send", "-a", "行情", "-u", urg, alertSummary, alertBody])
        }
    }

    function triggerPreemptAlert(kind, title, detail, durationMs, sendDesktop, source, extra) {
        const opts = extra || {}
        const src = source || ((kind === "up" || kind === "down") ? "market" : "system")
        const appLabel = opts.app !== undefined ? String(opts.app) : (src === "market" ? "行情" : "通知")
        const visual = resolveAppVisual(appLabel, opts.appIcon || "", opts.desktopEntry || "", opts.image || "", opts.icon || "", kind)
        let badge = opts.badge !== undefined ? String(opts.badge) : ""
        if (!badge) {
            if (kind === "up") badge = "上冲"
            else if (kind === "down") badge = src === "market" ? "下杀" : "紧急"
        }
        const item = {
            kind: kind || "notif",
            source: src,
            app: appLabel,
            title: String(title || ""),
            summary: opts.summary !== undefined ? String(opts.summary) : String(title || ""),
            body: opts.body !== undefined ? String(opts.body) : String(detail || ""),
            detail: String(detail || ""),
            badge: badge,
            actionLabel: opts.actionLabel !== undefined ? String(opts.actionLabel) : (src === "market" ? "查看行情" : ""),
            timeText: opts.timeText || "刚刚",
            image: opts.image !== undefined ? String(opts.image) : visual.image,
            icon: opts.icon !== undefined ? String(opts.icon) : visual.icon,
            accent: opts.accent !== undefined ? opts.accent : visual.accent,
            wrapper: opts.wrapper || null,
            suppressSound: Boolean(opts.suppressSound),
            durationMs: durationMs || 8000,
            sendDesktop: !!sendDesktop
        }
        root.recordRecentMessage({
            id: opts.msgId || (String(Date.now()) + "_" + appLabel + "_" + item.summary.slice(0, 16)),
            kind: item.kind,
            source: item.source,
            app: item.app,
            summary: item.summary,
            body: item.body,
            badge: item.badge,
            image: item.image,
            icon: item.icon,
            accent: item.accent,
            tsMs: Number(opts.tsMs || Date.now())
        }, true)
        if (alertActive) {
            const q = alertQueue.slice()
            if (q.length < 4) {
                q.push(item)
                alertQueue = q
            }
            return
        }
        showAlertItem(item)
    }

    function dismissAlert() {
        alertCountdownTimer.stop()
        alertHovered = false
        alertPausedLeftMs = 0
        if (alertQueue.length > 0) {
            const q = alertQueue.slice()
            const next = q.shift()
            alertQueue = q
            showAlertItem(next)
            return
        }
        alertActive = false
        alertWrapperRef = null
        alertRemainRatio = 0
    }

    function dismissAllAlerts() {
        alertQueue = []
        alertCountdownTimer.stop()
        alertHovered = false
        alertPausedLeftMs = 0
        alertActive = false
        alertWrapperRef = null
        alertRemainRatio = 0
    }

    function activateCurrentAlert() {
        if (alertSource === "market") {
            mainTab = 1
            dismissAllAlerts()
            triggerPopout()
            return
        }
        const w = alertWrapperRef
        if (w && w.actions && w.actions.length > 0) {
            try { w.actions[0].invoke() } catch (_) {}
            dismissAlert()
            return
        }
        dismissAlert()
    }

    Timer {
        id: alertCountdownTimer
        interval: 60
        repeat: true
        running: false
        onTriggered: {
            if (root.alertHovered) return
            const left = root.alertEndMs - Date.now()
            if (left <= 0) root.dismissAlert()
            else root.alertRemainRatio = Math.max(0, Math.min(1, left / root.alertDurationMs))
        }
    }

    // Intercept ALL DMS desktop notifications onto the Dynamic Island Drop-Down Card (replaces top-right popups!)
    function syncIncomingNotifications() {
        if (typeof NotificationService === "undefined" || !NotificationService.allWrappers) return
        const wrappers = NotificationService.allWrappers
        const nextSeen = Object.assign({}, root.seenNotifIds)
        for (let i = 0; i < wrappers.length; i++) {
            const w = wrappers[i]
            if (!w || !w.notification) continue
            const id = String(w.notification.id) + "@" + (w.time ? w.time.getTime() : 0)
            if (nextSeen[id]) continue
            nextSeen[id] = true
            if (!root.notifMonitorReady) continue
            if (!root.islandNotifications) continue
            const app = String(w.appName || w.notification.appName || "").trim()
            const sum = String(w.summary || w.notification.summary || "").trim()
            const body = String(w.body || w.notification.body || "").replace(/\s+/g, " ").trim()
            // Avoid double-alerting our own Kairos notifications when already pushed directly
            if (app === "行情" && root.alertActive && root.alertSource === "market") continue
            const summaryLine = sum || body || app
            const bodyLine = (sum && body && body !== sum) ? body : ""
            const fullText = [app, summaryLine, bodyLine].filter(Boolean).join(" · ")
            if (!summaryLine) continue
            const urg = w.urgency
            const isCrit = (urg === NotificationUrgency.Critical || urg === 2 || String(urg).toLowerCase().indexOf("critical") >= 0)
            const kind = isCrit
                ? (fullText.indexOf("上冲") >= 0 ? "up" : "down")
                : (fullText.indexOf("上冲") >= 0 ? "up" : (fullText.indexOf("下杀") >= 0 ? "down" : "notif"))
            const vis = resolveAppVisual(app, w.appIcon || "", w.desktopEntry || "", w.displayImage || "", w.fallbackIconName || "", kind)
            const acts = w.actions || []
            const actLabel = acts.length > 0 ? String(acts[0].text || "打开") : (app === "行情" ? "查看行情" : "")
            const hints = (w.notification && w.notification.hints) ? w.notification.hints : ({})
            const suppressSnd = Boolean(hints["suppress-sound"])
            root.triggerPreemptAlert(
                kind,
                fullText,
                bodyLine,
                isCrit ? 12000 : 7500,
                false,
                app === "行情" ? "market" : "system",
                {
                    app: app || "系统通知",
                    summary: summaryLine,
                    body: bodyLine,
                    badge: isCrit ? (fullText.indexOf("上冲") >= 0 ? "上冲" : (app === "行情" ? "下杀" : "紧急")) : "",
                    actionLabel: actLabel,
                    timeText: "刚刚",
                    image: vis.image,
                    icon: vis.icon,
                    accent: vis.accent,
                    wrapper: w,
                    suppressSound: suppressSnd,
                    msgId: "notif_" + id,
                    tsMs: w.time ? w.time.getTime() : Date.now()
                }
            )
        }
        // Keep seen map bounded
        const keys = Object.keys(nextSeen)
        if (keys.length > 200) {
            const trimmed = {}
            for (let k = keys.length - 100; k < keys.length; k++) trimmed[keys[k]] = true
            root.seenNotifIds = trimmed
        } else {
            root.seenNotifIds = nextSeen
        }
        root.notifMonitorReady = true
    }

    Connections {
        target: typeof NotificationService !== "undefined" ? NotificationService : null
        function onAllWrappersChanged() {
            root.syncIncomingNotifications()
        }
        function onNotificationsChanged() {
            root.syncIncomingNotifications()
        }
        function onHistoryLoadedChanged() {
            root.seedHistoryFromDMS()
        }
        function onHistoryListChanged() {
            if (!root.historySeeded) root.seedHistoryFromDMS()
        }
    }

    // ==================== SIMULATION STATE (E2E ONLY, OFF BY DEFAULT) ====================
    property bool simActive: false
    property bool simPlaying: false
    property string simLyric: ""
    property string simTrackTitle: ""
    property string simTrackArtist: ""

    // ==================== CLOCK & PERPETUAL CALENDAR STATE ====================
    property var nowDate: new Date()
    property int calYear: nowDate.getFullYear()
    property int calMonth: nowDate.getMonth() + 1
    property int selYear: nowDate.getFullYear()
    property int selMonth: nowDate.getMonth() + 1
    property int selDay: nowDate.getDate()

    readonly property var selectedLunar: Lunar.solarToLunar(selYear, selMonth, selDay)
    readonly property var calGrid: Lunar.buildMonthGrid(calYear, calMonth)

    function pad2(n) { return n < 10 ? "0" + n : String(n) }

    readonly property string timeShort: pad2(nowDate.getHours()) + ":" + pad2(nowDate.getMinutes())
    readonly property string dateShort: {
        const w = ["日", "一", "二", "三", "四", "五", "六"][nowDate.getDay()]
        return pad2(nowDate.getMonth() + 1) + "/" + pad2(nowDate.getDate()) + " 周" + w
    }

    function calMoveMonth(delta) {
        let y = calYear
        let m = calMonth + delta
        while (m < 1) { m += 12; y -= 1 }
        while (m > 12) { m -= 12; y += 1 }
        calYear = Math.max(1900, Math.min(2100, y))
        calMonth = m
    }

    function calMoveYear(delta) {
        calYear = Math.max(1900, Math.min(2100, calYear + delta))
    }

    function calResetToday() {
        const d = new Date()
        nowDate = d
        calYear = d.getFullYear()
        calMonth = d.getMonth() + 1
        selYear = calYear
        selMonth = calMonth
        selDay = d.getDate()
    }

    function calSelect(y, m, d) {
        calYear = y; calMonth = m; selYear = y; selMonth = m; selDay = d
    }

    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: {
            const d = new Date()
            if (d.getMinutes() !== root.nowDate.getMinutes() || d.getDate() !== root.nowDate.getDate()) {
                root.nowDate = d
            }
        }
    }

    // ==================== MUSIC, PLAYLISTS, LIKED & LOOP MODE ====================
    property int mainTab: 0         // 0=音乐, 1=行情, 2=日历, 3=开关
    property int musicSubTab: 0     // 0=搜索, 1=我喜欢, 2=歌单, 3=台词, 4=账号
    property string searchQuery: ""
    property var searchResults: []
    property var likedTracks: []
    property var userPlaylists: []
    property var openedPlaylist: null      // { id, title, isRecommend }
    property var playlistTracks: []
    property var likedIds: ({})
    property bool loggedIn: false
    property string musicid: ""
    property string qrPath: ""
    property string qrStatus: ""
    property bool loading: false
    property string statusMsg: ""

    property var currentQqmTrack: null
    property bool qqmPlaying: false
    property int qqmPosMs: 0
    property int qqmDurMs: 0
    property string qqmMode: "loop"        // "order" | "loop" | "single" | "shuffle"
    property int qqmVolume: 80

    property var lyricLines: []
    property int currentLyricIdx: -1
    property string loadedLyricMid: ""
    property string lastMprisLyricKey: ""

    readonly property var mpris: MprisController.activePlayer
    readonly property bool mprisPlaying: mpris !== null && mpris.isPlaying
    readonly property bool useQqmSource: qqmPlaying || (!mprisPlaying && currentQqmTrack !== null)
    readonly property bool isPlaying: simActive ? simPlaying : (qqmPlaying || mprisPlaying)
    readonly property bool hasTrack: (simActive && simTrackTitle.length > 0)
        || (useQqmSource && currentQqmTrack !== null)
        || (mpris !== null && (mpris.trackTitle || "").length > 0)

    readonly property bool musicBarVisible: showMusic && isPlaying
    readonly property bool tickerBarVisible: showTicker && tickerSymbols.length > 0

    readonly property string trackTitle: {
        if (simActive && simTrackTitle.length > 0) return simTrackTitle
        if (useQqmSource && currentQqmTrack && currentQqmTrack.name) return currentQqmTrack.name
        if (mpris && mpris.trackTitle) return mpris.trackTitle
        return ""
    }
    readonly property string trackArtist: {
        if (simActive && simTrackArtist.length > 0) return simTrackArtist
        if (useQqmSource && currentQqmTrack) return currentQqmTrack.singers || currentQqmTrack.singer || ""
        if (mpris && mpris.trackArtist) return mpris.trackArtist
        return ""
    }
    readonly property string trackArt: {
        if (useQqmSource && currentQqmTrack) return currentQqmTrack.cover || currentQqmTrack.cover_url || ""
        if (mpris && mpris.trackArtUrl) return mpris.trackArtUrl
        return ""
    }
    readonly property int trackPosMs: {
        if (simActive) return 96000
        if (useQqmSource && currentQqmTrack) return qqmPosMs
        if (mpris && mpris.position !== undefined) return Math.round(Number(mpris.position) * 1000)
        return 0
    }
    readonly property int trackDurMs: {
        if (simActive) return 223000
        if (useQqmSource && currentQqmTrack) return qqmDurMs
        if (mpris && mpris.length !== undefined) return Math.round(Number(mpris.length) * 1000)
        return 0
    }
    readonly property real trackProgress: trackDurMs > 0 ? Math.min(1, Math.max(0, trackPosMs / trackDurMs)) : 0

    readonly property string playModeLabel: {
        const m = String(qqmMode || "loop").toLowerCase()
        if (m === "single") return "单曲循环"
        if (m === "shuffle") return "随机播放"
        if (m === "order") return "顺序播放"
        return "列表循环"
    }

    readonly property string playModeShort: {
        const m = String(qqmMode || "loop").toLowerCase()
        if (m === "single") return "单曲"
        if (m === "shuffle") return "随机"
        if (m === "order") return "顺序"
        return "循环"
    }

    readonly property string currentLyricText: {
        if (simActive && simLyric.length > 0) return simLyric
        if (currentLyricIdx >= 0 && currentLyricIdx < lyricLines.length) {
            return lyricLines[currentLyricIdx].text || ""
        }
        return ""
    }
    readonly property string pillMusicText: {
        if (isPlaying && showLyrics && currentLyricText.length > 0) return currentLyricText
        if (hasTrack && trackTitle.length > 0) return trackTitle
        return "音乐"
    }

    onTrackTitleChanged: {
        if (simActive || useQqmSource || qqmPlaying || !mpris || !trackTitle) return
        const mId = String((mpris.identity || "") + " " + (mpris.dbusName || "")).toLowerCase()
        if (mId.indexOf("qqmusic") >= 0) return
        const key = trackTitle + "|" + trackArtist
        if (key === lastMprisLyricKey) return
        lastMprisLyricKey = key
        const q = (trackTitle + " " + trackArtist).trim()
        if (q.length > 0) {
            mprisLyricLookupProc.running = false
            mprisLyricLookupProc.command = ["qqm", "ctl", "search", q]
            mprisLyricLookupProc.running = true
        }
    }

    Timer {
        interval: 400
        repeat: true
        running: !root.simActive && root.surfaceLive && (root.musicBarVisible || root.interactionActive) && root.showLyrics && !root.useQqmSource && root.mprisPlaying && root.lyricLines.length > 0
        onTriggered: {
            if (root.mpris && root.mpris.position !== undefined) {
                root.updateCurrentLyric(Number(root.mpris.position) * 1000)
            }
        }
    }

    property real wavePhase: 0
    Timer {
        interval: 100
        repeat: true
        running: root.surfaceLive && root.musicBarVisible && root.showVisualizer
        onTriggered: root.wavePhase = (root.wavePhase + 0.38) % 628.0
    }

    Timer {
        interval: root.qqmPlaying ? 650 : (root.interactionActive ? 2000 : 4000)
        repeat: true
        running: !root.simActive && root.surfaceLive && (root.showMusic || root.interactionActive)
        onTriggered: {
            if (!statusProc.running) statusProc.running = true
        }
    }

    function updateCurrentLyric(posMs) {
        if (!lyricLines || lyricLines.length === 0) {
            currentLyricIdx = -1
            return
        }
        let idx = -1
        for (let i = 0; i < lyricLines.length; i++) {
            if (lyricLines[i].time_ms <= posMs + 200) idx = i
            else break
        }
        currentLyricIdx = idx
    }

    function loadLyricsForMid(mid) {
        if (!mid || mid === loadedLyricMid) return
        loadedLyricMid = mid
        lyricLines = []
        currentLyricIdx = -1
        lyricProc.running = false
        lyricProc.command = ["qqm", "ctl", "lyric", mid]
        lyricProc.running = true
    }

    // ==================== REAL-TIME WS TICKER & KAIROS STATE ====================
    property var tickerPrices: ({})
    property var tickerRawPrices: ({})
    property string tickerSource: ""
    property string tickerUpdatedAt: ""
    property bool tickerOk: true
    property int tickerCycleIdx: 0

    readonly property int tickerVisibleCount: {
        if (!tickerBarVisible || tickerSymbols.length === 0) return 0
        const maxVisible = musicBarVisible ? 4 : 5
        return Math.min(maxVisible, tickerSymbols.length)
    }

    readonly property var barTickerPairs: {
        const syms = tickerSymbols
        const cnt = tickerVisibleCount
        if (cnt === 0 || syms.length === 0) return []
        const out = []
        const start = syms.length > cnt ? (tickerCycleIdx % syms.length) : 0
        for (let i = 0; i < cnt; i++) {
            const sym = syms[(start + i) % syms.length]
            out.push({
                symbol: sym,
                label: shortSym(sym),
                price: root.tickerOk ? formatPrice(tickerPrices[sym], tickerRawPrices[sym]) : "--"
            })
        }
        return out
    }

    Timer {
        interval: 5500
        repeat: true
        running: root.surfaceLive && root.tickerBarVisible && root.tickerSymbols.length > root.tickerVisibleCount && root.tickerVisibleCount > 0
        onTriggered: root.tickerCycleIdx = (root.tickerCycleIdx + 1) % Math.max(1, root.tickerSymbols.length)
    }

    property string kairosState: "OFFLINE"
    property real kairosRet60: 0
    property real kairosRet300: 0
    property real kairosZ60: 0
    property real kairosUpBreadth: 0
    property real kairosDownBreadth: 0
    property int kairosSymbols: 0
    property string kairosUpdatedAt: ""
    property var kairosEvents: []
    property var kairosNotices: []
    property string lastEventTs: ""
    property string lastNoticeId: ""
    property bool kairosInitialized: false

    readonly property bool kairosIsImpulse: kairosState === "IMPULSE_UP" || kairosState === "IMPULSE_DOWN"
    readonly property string kairosStateCn: {
        if (kairosState === "IMPULSE_UP") return "上冲异动"
        if (kairosState === "IMPULSE_DOWN") return "下杀异动"
        if (kairosState === "DECAY") return "异动回落"
        if (kairosState === "QUIET") return "行情平稳"
        return "未连接"
    }
    readonly property color kairosStateColor: {
        if (kairosState === "IMPULSE_UP") return "#30d158"
        if (kairosState === "IMPULSE_DOWN") return "#ff453a"
        if (kairosState === "DECAY") return "#f5a524"
        return Theme.surfaceText
    }

    function focusKairosApp() {
        Quickshell.execDetached([
            "sh", "-c",
            "ID=$(niri msg -j windows 2>/dev/null | node -e 'const s=require(\"fs\").readFileSync(0,\"utf8\");try{const w=JSON.parse(s).find(x=>/kairos/i.test((x.app_id||\"\")+\" \"+(x.title||\"\")));if(w)console.log(w.id)}catch{}'); if [ -n \"$ID\" ]; then niri msg action focus-window --id \"$ID\"; else notify-send -a 行情 '行情客户端未运行' '请先启动行情客户端'; fi"
        ])
    }

    // ==================== PERSISTENT WEBSOCKET & KAIROS WORKER ====================
    property int workerRestartDelayMs: 2000
    property string lastWorkerError: ""
    readonly property string workerScriptPath: {
        const home = Quickshell.env("HOME") || ""
        return home + "/.config/dms/plugins/QQMusicIsland/island-data.mjs"
    }

    function scheduleWorkerRestart() {
        if (root._destroying || workerRestartTimer.running) return
        workerRestartTimer.interval = root.workerRestartDelayMs
        root.workerRestartDelayMs = Math.min(30000, root.workerRestartDelayMs * 2)
        workerRestartTimer.restart()
    }

    function pushWorkerConfig() {
        if (!dataWorker.running) return
        try {
            const payload = JSON.stringify({
                cmd: "config",
                symbols: root.tickerSymbols,
                tickerEnabled: root.showTicker,
                kairosEnabled: root.kairosAlertNotify || root.interactionActive
            }) + "\n"
            dataWorker.write(payload)
        } catch (_) {}
    }

    function handleWorkerMessage(line) {
        if (!line || line.trim().length === 0) return
        try {
            const msg = JSON.parse(line)
            root.workerRestartDelayMs = 2000
            root.lastWorkerError = ""
            if (msg.type === "ticker") {
                root.tickerOk = !!msg.ok
                root.tickerSource = String(msg.source || "")
                if (msg.ok && msg.updatedAt) root.tickerUpdatedAt = String(msg.updatedAt)
                if (msg.prices && typeof msg.prices === "object") root.tickerPrices = msg.prices
                if (msg.rawPrices && typeof msg.rawPrices === "object") root.tickerRawPrices = msg.rawPrices
            } else if (msg.type === "kairos") {
                root.kairosState = String(msg.state || "OFFLINE")
                root.kairosRet60 = Number(msg.ret60 || 0)
                root.kairosRet300 = Number(msg.ret300 || 0)
                root.kairosZ60 = Number(msg.z60 || 0)
                root.kairosUpBreadth = Number(msg.upBreadth || 0)
                root.kairosDownBreadth = Number(msg.downBreadth || 0)
                root.kairosSymbols = Number(msg.symbols || 0)
                root.kairosUpdatedAt = String(msg.updatedAt || "")
                root.kairosEvents = Array.isArray(msg.events) ? msg.events : []
                root.kairosNotices = Array.isArray(msg.notices) ? msg.notices : []

                const newestEv = root.kairosEvents.length > 0 ? root.kairosEvents[0] : null
                const newestNotice = root.kairosNotices.length > 0 ? root.kairosNotices[0] : null

                if (root.kairosInitialized && root.kairosAlertNotify) {
                    if (newestEv && newestEv.rawTs && newestEv.rawTs !== root.lastEventTs) {
                        const isDown = newestEv.direction === "DOWN"
                        const dirCn = isDown ? "下杀" : "上冲"
                        const sign = newestEv.ret60 >= 0 ? "+" : ""
                        const lead = newestEv.leaders && newestEv.leaders.length > 0
                            ? (" · " + newestEv.leaders.slice(0, 2).join(" / "))
                            : ""
                        root.triggerPreemptAlert(
                            isDown ? "down" : "up",
                            "行情 " + dirCn + " " + sign + newestEv.ret60.toFixed(2) + "%" + lead,
                            "BTC " + (newestEv.btc >= 0 ? "+" : "") + newestEv.btc.toFixed(2) + "% · ETH " + (newestEv.eth >= 0 ? "+" : "") + newestEv.eth.toFixed(2) + "%",
                            12000,
                            true,
                            "market"
                        )
                    }
                    if (newestNotice && newestNotice.id && newestNotice.id !== root.lastNoticeId) {
                        const sign = newestNotice.pct >= 0 ? "+" : ""
                        const pctStr = newestNotice.pct !== 0 ? (" " + sign + newestNotice.pct.toFixed(2) + "%") : ""
                        root.triggerPreemptAlert(
                            newestNotice.pct < 0 ? "down" : (newestNotice.pct > 0 ? "up" : "notice"),
                            shortSym(newestNotice.symbol) + pctStr + (newestNotice.summary ? (" · " + newestNotice.summary) : ""),
                            newestNotice.summary || "触发异动条件",
                            12000,
                            true,
                            "market"
                        )
                    }
                }

                if (newestEv && newestEv.rawTs) root.lastEventTs = newestEv.rawTs
                if (newestNotice && newestNotice.id) root.lastNoticeId = newestNotice.id
                root.kairosInitialized = true
            }
        } catch (_) {}
    }

    Process {
        id: dataWorker
        command: ["node", root.workerScriptPath]
        stdinEnabled: true
        running: true
        stdout: SplitParser {
            onRead: line => root.handleWorkerMessage(line)
        }
        stderr: SplitParser {
            onRead: line => {
                if (line && line.trim().length > 0) root.lastWorkerError = String(line).slice(0, 160)
            }
        }
        onStarted: Qt.callLater(root.pushWorkerConfig)
        onRunningChanged: {
            if (!running && !root._destroying) root.scheduleWorkerRestart()
        }
        onExited: root.scheduleWorkerRestart()
    }

    Timer {
        id: workerRestartTimer
        interval: 2000
        repeat: false
        onTriggered: {
            if (!root._destroying && !dataWorker.running) dataWorker.running = true
        }
    }

    property bool _destroying: false
    Component.onCompleted: {
        statusProc.running = true
        Qt.callLater(refreshAccount)
        Qt.callLater(pushWorkerConfig)
        Qt.callLater(applyNotificationRouting)
        Qt.callLater(syncIncomingNotifications)
        Qt.callLater(seedHistoryFromDMS)
        Qt.callLater(syncAudioMuteForScreenState)
    }
    Component.onDestruction: {
        _destroying = true
        workerRestartTimer.stop()
        alertCountdownTimer.stop()
        dataWorker.running = false
        if (typeof NotificationService !== "undefined" && NotificationService.disablePopups) {
            NotificationService.disablePopups(false)
        }
        if (typeof AudioService !== "undefined" && AudioService.notificationsAudioMuted !== undefined) {
            AudioService.notificationsAudioMuted = false
        }
    }

    onInteractionActiveChanged: {
        if (interactionActive && alertActive) {
            if (alertSource === "market") mainTab = 1
            dismissAllAlerts()
        }
        if (interactionActive && mainTab === 4) {
            unreadMessageCount = 0
        }
    }
    onMainTabChanged: {
        if (mainTab === 4) unreadMessageCount = 0
    }

    // ==================== MUSIC ACTIONS ====================
    function isTrackLiked(id) { return !!likedIds[String(id)] }

    function setLikedLocal(id, val) {
        const copy = Object.assign({}, likedIds)
        if (val) copy[String(id)] = true
        else delete copy[String(id)]
        likedIds = copy
    }

    function refreshAccount() {
        if (!accountProc.running) accountProc.running = true
    }

    function doSearch(query) {
        const q = (query || "").trim()
        if (!q) return
        searchQuery = q
        mainTab = 0
        musicSubTab = 0
        loading = true
        statusMsg = "搜索中..."
        searchProc.running = false
        searchProc.command = ["qqm", "ctl", "search", q]
        searchProc.running = true
    }

    function loadLiked() {
        mainTab = 0
        musicSubTab = 1
        loading = true
        statusMsg = "加载我喜欢..."
        likedProc.running = false
        likedProc.running = true
    }

    function loadPlaylists() {
        mainTab = 0
        musicSubTab = 2
        openedPlaylist = null
        loading = true
        statusMsg = "加载歌单..."
        playlistsProc.running = false
        playlistsProc.running = true
    }

    function openPlaylist(pl) {
        if (!pl) return
        openedPlaylist = pl
        playlistTracks = []
        loading = true
        statusMsg = "加载歌单歌曲..."
        playlistDetailProc.running = false
        if (pl.isRecommend) {
            playlistDetailProc.command = ["qqm", "ctl", "recommend"]
        } else {
            playlistDetailProc.command = ["qqm", "ctl", "playlist", String(pl.id)]
        }
        playlistDetailProc.running = true
    }

    function playFromList(tracks, index) {
        if (!tracks || index < 0 || index >= tracks.length) return
        simActive = false
        // Keep payload well under Linux MAX_ARG_STRLEN (128KB) while passing raw UTF-8 directly (no Qt.btoa double-encoding!)
        let sendTracks = tracks
        let sendIdx = index
        let payload = JSON.stringify({ tracks: sendTracks, index: sendIdx })
        if (payload.length > 90000) {
            const half = 40
            const start = Math.max(0, Math.min(tracks.length - 80, index - half))
            sendTracks = tracks.slice(start, start + 80)
            sendIdx = index - start
            payload = JSON.stringify({ tracks: sendTracks, index: sendIdx })
        }
        currentQqmTrack = sendTracks[sendIdx]
        qqmPlaying = true
        statusMsg = ""
        mprisLyricLookupProc.running = false
        if (currentQqmTrack.mid) loadLyricsForMid(currentQqmTrack.mid)
        playProc.running = false
        playProc.command = ["sh", "-c", "printf '%s' \"$1\" | qqm ctl play-json", "_", payload]
        playProc.running = true
    }

    function toggleLikeTrack(track) {
        if (!track || !track.id) return
        if (!loggedIn) {
            mainTab = 0
            musicSubTab = 4
            statusMsg = "请先在账号页扫码登录 QQ 音乐"
            return
        }
        const want = !isTrackLiked(track.id)
        setLikedLocal(track.id, want)
        statusMsg = want ? "已加入我喜欢" : "已取消收藏"
        likeProc.running = false
        likeProc.command = ["qqm", "ctl", want ? "like" : "unlike", String(track.id), String(track.song_type || 0)]
        likeProc.running = true
    }

    function cyclePlayMode() {
        if (useQqmSource) {
            // Optimistic UI cycle: loop -> single -> shuffle -> order -> loop
            const nextMap = { "order": "loop", "loop": "single", "single": "shuffle", "shuffle": "order" }
            qqmMode = nextMap[qqmMode] || "loop"
            modeProc.running = false
            modeProc.command = ["qqm", "ctl", "mode", qqmMode]
            modeProc.running = true
            return
        }
        if (mpris) {
            // Fallback cycle for external MPRIS player
            if (mpris.shuffleSupported && mpris.loopSupported) {
                if (mpris.shuffle) {
                    mpris.shuffle = false
                    mpris.loopState = 1 // Track
                    qqmMode = "single"
                } else {
                    mpris.shuffle = true
                    qqmMode = "shuffle"
                }
            }
        }
    }

    function seekToRatio(ratio) {
        const r = Math.min(1, Math.max(0, Number(ratio)))
        if (trackDurMs <= 0) return
        const targetMs = Math.round(trackDurMs * r)
        if (useQqmSource) {
            qqmPosMs = targetMs
            updateCurrentLyric(targetMs)
            Quickshell.execDetached(["qqm", "ctl", "seek", String(targetMs)])
        } else if (mpris && mpris.canSeek) {
            mpris.position = targetMs / 1000.0
            updateCurrentLyric(targetMs)
        }
    }

    function startQrLogin(kind) {
        qrPath = ""
        qrStatus = "正在获取二维码..."
        qrProc.running = false
        qrProc.command = ["qqm", "ctl", "login-qr", kind]
        qrProc.running = true
    }

    function logout() {
        qrProc.running = false
        qrPath = ""
        qrStatus = ""
        logoutProc.running = false
        logoutProc.running = true
    }

    function mediaAction(act) {
        if (useQqmSource) {
            Quickshell.execDetached(["qqm", "ctl", act])
            return
        }
        if (mpris) {
            if (act === "prev" && mpris.canGoPrevious) { mpris.previous(); return }
            if (act === "next" && mpris.canGoNext) { mpris.next(); return }
            if (act === "toggle" && mpris.canTogglePlaying) { mpris.togglePlaying(); return }
        }
        Quickshell.execDetached(["qqm", "ctl", act])
    }

    // ==================== IPC FOR KEYBINDS & AUTOMATED E2E ====================
    IpcHandler {
        target: "island"

        function toggle() {
            if (root.interactionActive) root.closePopout()
            else root.triggerPopout()
        }
        function open() { root.triggerPopout() }
        function close() { root.closePopout() }
        function setTab(idx: string) {
            const n = parseInt(idx)
            if (!isNaN(n) && n >= 0 && n <= 4) root.mainTab = n
        }
        function setMusicSub(idx: string) {
            const n = parseInt(idx)
            if (!isNaN(n) && n >= 0 && n <= 4) {
                root.musicSubTab = n
                if (n === 1) root.loadLiked()
                if (n === 2) root.loadPlaylists()
            }
        }
        function search(q: string) { root.doSearch(q) }
        function calJump(ymd: string) {
            const p = String(ymd).split("-")
            if (p.length === 3) root.calSelect(parseInt(p[0]), parseInt(p[1]), parseInt(p[2]))
        }
        function calReset() { root.calResetToday() }
        function setToggle(key: string, val: string) {
            root.saveSetting(key, val === "1" || val === "true")
        }
        function setSymbols(csv: string) {
            const arr = String(csv || "").split(",").map(s => root.normalizeSymbol(s)).filter(Boolean)
            root.saveSetting("tickerSymbols", arr)
        }
        function simMusic(playing: string, title: string, lyric: string) {
            root.simActive = true
            root.simPlaying = (playing === "1" || playing === "true")
            root.simTrackTitle = title || ""
            root.simTrackArtist = "周杰伦"
            root.simLyric = lyric || ""
        }
        function simAlert(kind: string, title: string, detail: string, notifyFlag: string) {
            root.triggerPreemptAlert(kind, title, detail, 10000, notifyFlag === "1", (kind === "up" || kind === "down") ? "market" : "system")
        }
        function dismissAlert() { root.dismissAllAlerts() }
        function clearSim() {
            root.simActive = false
            root.simPlaying = false
            root.simLyric = ""
            root.simTrackTitle = ""
            root.simTrackArtist = ""
            root.dismissAllAlerts()
        }
    }

    // ==================== BACKEND MUSIC PROCESSES ====================
    Process {
        id: statusProc
        command: ["qqm", "ctl", "status", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const st = JSON.parse(text)
                    root.qqmPlaying = (st.status === "playing")
                    root.qqmPosMs = Number(st.position_ms || 0)
                    root.qqmDurMs = Number(st.duration_ms || 0)
                    if (typeof st.mode === "string" && st.mode.length > 0) root.qqmMode = st.mode.toLowerCase()
                    if (typeof st.volume === "number") root.qqmVolume = st.volume
                    if (st.track && st.track.mid) {
                        if (!root.currentQqmTrack || root.currentQqmTrack.mid !== st.track.mid) {
                            root.currentQqmTrack = st.track
                            root.loadLyricsForMid(st.track.mid)
                        }
                        root.updateCurrentLyric(root.qqmPosMs)
                    } else if (!root.qqmPlaying) {
                        root.currentQqmTrack = null
                    }
                } catch (_) {
                    root.qqmPlaying = false
                }
            }
        }
    }

    Process {
        id: modeProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const obj = JSON.parse(text)
                    if (obj && typeof obj.mode === "string") root.qqmMode = obj.mode.toLowerCase()
                } catch (_) {}
            }
        }
    }

    Process {
        id: mprisLyricLookupProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.useQqmSource || root.qqmPlaying) return
                try {
                    const arr = JSON.parse(text)
                    if (Array.isArray(arr) && arr.length > 0 && arr[0].mid) {
                        root.loadLyricsForMid(arr[0].mid)
                    }
                } catch (_) {}
            }
        }
    }

    Process {
        id: lyricProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const arr = JSON.parse(text)
                    root.lyricLines = Array.isArray(arr) ? arr : []
                    root.updateCurrentLyric(root.qqmPosMs)
                } catch (_) {
                    root.lyricLines = []
                }
            }
        }
    }

    Process {
        id: accountProc
        command: ["qqm", "ctl", "account"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const obj = JSON.parse(text)
                    root.loggedIn = !!obj.logged_in
                    root.musicid = obj.musicid ? String(obj.musicid) : (obj.uin ? String(obj.uin) : "")
                    if (Array.isArray(obj.liked_ids)) {
                        const map = {}
                        for (let i = 0; i < obj.liked_ids.length; i++) map[String(obj.liked_ids[i])] = true
                        root.likedIds = map
                    }
                } catch (_) {
                    root.loggedIn = false
                    root.musicid = ""
                }
            }
        }
    }

    Process {
        id: searchProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.loading = false
                try {
                    const arr = JSON.parse(text)
                    root.searchResults = Array.isArray(arr) ? arr : []
                    root.statusMsg = root.searchResults.length > 0 ? "" : "未找到匹配歌曲"
                } catch (_) {
                    root.searchResults = []
                    root.statusMsg = "搜索失败"
                }
            }
        }
    }

    Process {
        id: likedProc
        command: ["qqm", "ctl", "liked"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.loading = false
                try {
                    const arr = JSON.parse(text)
                    root.likedTracks = Array.isArray(arr) ? arr : []
                    const map = Object.assign({}, root.likedIds)
                    for (let i = 0; i < root.likedTracks.length; i++) map[String(root.likedTracks[i].id)] = true
                    root.likedIds = map
                    root.statusMsg = root.likedTracks.length > 0 ? "" : "我喜欢列表为空"
                } catch (_) {
                    root.likedTracks = []
                    root.statusMsg = "请先在账号页扫码登录"
                }
            }
        }
    }

    Process {
        id: playlistsProc
        command: ["qqm", "ctl", "playlists"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.loading = false
                try {
                    const arr = JSON.parse(text)
                    root.userPlaylists = Array.isArray(arr) ? arr : []
                    root.statusMsg = ""
                } catch (_) {
                    root.userPlaylists = []
                    root.statusMsg = root.loggedIn ? "加载歌单失败" : "请先在账号页扫码登录"
                }
            }
        }
    }

    Process {
        id: playlistDetailProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.loading = false
                try {
                    const arr = JSON.parse(text)
                    root.playlistTracks = Array.isArray(arr) ? arr : []
                    root.statusMsg = root.playlistTracks.length > 0 ? "" : "歌单为空"
                } catch (_) {
                    root.playlistTracks = []
                    root.statusMsg = "加载歌单歌曲失败"
                }
            }
        }
    }

    Process { id: playProc; command: ["true"] }

    Process {
        id: likeProc
        command: ["true"]
        stderr: StdioCollector {
            onStreamFinished: {
                if (text && text.trim().length > 0) root.statusMsg = "收藏操作失败"
            }
        }
    }

    Process {
        id: qrProc
        command: ["true"]
        stdout: SplitParser {
            onRead: line => {
                try {
                    const ev = JSON.parse(line)
                    if (ev.event === "qr") {
                        root.qrPath = "file://" + ev.path + "?t=" + Date.now()
                        root.qrStatus = "请用手机扫描二维码"
                    } else if (ev.event === "status") {
                        root.qrStatus = String(ev.message || "等待扫码...")
                    } else if (ev.event === "done" || ev.event === "success") {
                        root.qrPath = ""
                        root.qrStatus = "登录成功"
                        root.loggedIn = true
                        root.musicid = String(ev.musicid || ev.uin || "")
                        root.refreshAccount()
                        root.loadLiked()
                    } else if (ev.event === "error") {
                        root.qrStatus = String(ev.message || "登录失败")
                    }
                } catch (_) {}
            }
        }
    }

    Process {
        id: logoutProc
        command: ["qqm", "ctl", "logout"]
        onExited: {
            root.loggedIn = false
            root.musicid = ""
            root.likedTracks = []
            root.userPlaylists = []
            root.likedIds = ({})
            root.statusMsg = "已退出登录"
        }
    }

    // ==================== FLOATING DYNAMIC ISLAND DROP-DOWN NOTIFICATION CARD ====================
    // Extends gracefully downward beneath the center island — never cramps the bar pill!
    PanelWindow {
        id: islandDropCard

        readonly property bool cardShouldShow: root.alertActive && !root.interactionActive && root.surfaceLive
        visible: cardShouldShow || cardContainer.opacity > 0.01
        screen: root.parentScreen || (Quickshell.screens.length > 0 ? Quickshell.screens[0] : null)

        WlrLayershell.namespace: "dms:island-notification-drop"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.exclusiveZone: -1
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        anchors {
            top: true
        }
        margins.top: Math.max(36, Math.round(root.barThickness) + 2)
        color: "transparent"

        implicitWidth: 428
        implicitHeight: Math.max(88, cardShell.implicitHeight + 22)

        Item {
            id: cardContainer
            anchors.horizontalCenter: parent.horizontalCenter
            y: islandDropCard.cardShouldShow ? 4 : -14
            width: 404
            height: cardShell.implicitHeight
            opacity: islandDropCard.cardShouldShow ? 1.0 : 0.0
            scale: islandDropCard.cardShouldShow ? 1.0 : 0.94
            transformOrigin: Item.Top

            Behavior on y {
                NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
            }
            Behavior on opacity {
                NumberAnimation { duration: 190; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
            }

            // Soft layered elevation shadow
            Rectangle {
                anchors.fill: cardShell
                anchors.margins: -3
                anchors.topMargin: 2
                anchors.bottomMargin: -6
                radius: 23
                color: Qt.rgba(0, 0, 0, 0.28)
            }
            Rectangle {
                anchors.fill: cardShell
                anchors.margins: -1
                anchors.topMargin: 1
                anchors.bottomMargin: -3
                radius: 21
                color: Qt.rgba(0, 0, 0, 0.34)
            }

            // Main Frosted Obsidian Dynamic Island Card
            Rectangle {
                id: cardShell
                width: parent.width
                implicitHeight: Math.max(70, cardMainRow.implicitHeight + 24)
                radius: 20
                clip: true
                border.width: 1
                border.color: {
                    const isUrg = root.alertKind === "up" || root.alertKind === "down"
                    return Theme.withAlpha(root.alertAccentColor, isUrg ? 0.36 : 0.22)
                }

                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.rgba(0.105, 0.110, 0.145, 0.97) }
                    GradientStop { position: 1.0; color: Qt.rgba(0.072, 0.076, 0.102, 0.97) }
                }

                // Subtle left-side brand ambient wash
                Rectangle {
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    width: 168
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Theme.withAlpha(root.alertAccentColor, (root.alertKind === "up" || root.alertKind === "down") ? 0.18 : 0.12) }
                        GradientStop { position: 1.0; color: "transparent" }
                    }
                }

                // Delicate specular top rim highlight
                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 18
                    anchors.rightMargin: 18
                    anchors.topMargin: 1
                    height: 1
                    color: Qt.rgba(1, 1, 1, 0.11)
                }

                HoverHandler {
                    id: cardHover
                    onHoveredChanged: root.alertHovered = hovered
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        if (mouse.button === Qt.RightButton) root.dismissAlert()
                        else root.activateCurrentAlert()
                    }
                }

                RowLayout {
                    id: cardMainRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    anchors.topMargin: 12
                    spacing: 12

                    // Left: High-res 42x42 App Icon / Contact Avatar (+ corner app badge when avatar is present)
                    Item {
                        Layout.preferredWidth: 44
                        Layout.preferredHeight: 44
                        Layout.alignment: Qt.AlignVCenter

                        Rectangle {
                            id: dropIconSquircle
                            anchors.centerIn: parent
                            width: 42
                            height: 42
                            radius: 12
                            color: (dropAvatarImg.status === Image.Ready || !root.alertIconIsVector)
                                ? Qt.rgba(1, 1, 1, 0.04)
                                : Theme.withAlpha(root.alertAccentColor, 0.18)
                            border.width: 1
                            border.color: (dropAvatarImg.status === Image.Ready || !root.alertIconIsVector)
                                ? Qt.rgba(1, 1, 1, 0.10)
                                : Theme.withAlpha(root.alertAccentColor, 0.30)
                            clip: true

                            Image {
                                id: dropAvatarImg
                                anchors.fill: parent
                                source: root.alertImage
                                fillMode: Image.PreserveAspectCrop
                                smooth: true
                                mipmap: true
                                asynchronous: true
                                visible: root.alertImage.length > 0 && status === Image.Ready
                            }

                            AppIconRenderer {
                                anchors.centerIn: parent
                                width: root.alertIconIsVector ? 26 : 34
                                height: width
                                visible: dropAvatarImg.status !== Image.Ready
                                iconValue: root.alertIcon
                                iconSize: root.alertIconIsVector ? 26 : 34
                                iconColor: root.alertAccentColor
                                materialIconSizeAdjustment: 2
                                fallbackText: root.alertApp.length > 0 ? root.alertApp.charAt(0).toUpperCase() : "N"
                                fallbackBackgroundColor: Theme.withAlpha(root.alertAccentColor, 0.22)
                                fallbackTextColor: root.alertAccentColor
                                fallbackRadius: 10
                            }
                        }

                        // iOS-style corner app badge when contact avatar is shown
                        Rectangle {
                            visible: dropAvatarImg.status === Image.Ready && root.alertIcon.length > 0
                            width: 18
                            height: 18
                            radius: 6
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            color: "#14151c"
                            border.width: 2
                            border.color: "#14151c"
                            clip: true

                            AppIconRenderer {
                                anchors.centerIn: parent
                                width: 14
                                height: 14
                                iconValue: root.alertIcon
                                iconSize: 14
                                iconColor: root.alertAccentColor
                                materialIconSizeAdjustment: 2
                                fallbackText: ""
                                fallbackBackgroundColor: "transparent"
                            }
                        }
                    }

                    // Middle: App Header + Bold Summary + Clean 2-Line Body
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            StyledText {
                                text: root.alertApp
                                color: (root.alertKind === "up" || root.alertKind === "down" || root.alertCustomAccent.a > 0)
                                    ? root.alertAccentColor
                                    : Qt.rgba(1, 1, 1, 0.72)
                                font.pixelSize: 12
                                font.weight: Font.Bold
                                maximumLineCount: 1
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                visible: root.alertBadgeText.length > 0
                                implicitWidth: badgeLabel.implicitWidth + 10
                                implicitHeight: 16
                                radius: 5
                                color: Theme.withAlpha(root.alertAccentColor, 0.20)
                                border.width: 1
                                border.color: Theme.withAlpha(root.alertAccentColor, 0.35)

                                StyledText {
                                    id: badgeLabel
                                    anchors.centerIn: parent
                                    text: root.alertBadgeText
                                    color: root.alertAccentColor
                                    font.pixelSize: 10
                                    font.weight: Font.Bold
                                }
                            }

                            StyledText {
                                text: root.alertTimeText
                                color: Qt.rgba(1, 1, 1, 0.42)
                                font.pixelSize: 11
                            }

                            Rectangle {
                                visible: root.alertQueue.length > 0
                                implicitWidth: dropQueueLabel.implicitWidth + 10
                                implicitHeight: 16
                                radius: 8
                                color: Theme.withAlpha(root.alertAccentColor, 0.20)

                                StyledText {
                                    id: dropQueueLabel
                                    anchors.centerIn: parent
                                    text: "+" + root.alertQueue.length
                                    color: root.alertAccentColor
                                    font.pixelSize: 10
                                    font.weight: Font.Bold
                                }
                            }

                            Item { Layout.fillWidth: true }

                            // Subtle action chip if notification is actionable
                            Rectangle {
                                visible: root.alertActionLabel.length > 0
                                implicitWidth: actBtnLabel.implicitWidth + 14
                                implicitHeight: 20
                                radius: 10
                                color: actBtnArea.containsMouse
                                    ? Theme.withAlpha(root.alertAccentColor, 0.30)
                                    : Theme.withAlpha(root.alertAccentColor, 0.16)
                                border.width: 1
                                border.color: Theme.withAlpha(root.alertAccentColor, 0.32)

                                StyledText {
                                    id: actBtnLabel
                                    anchors.centerIn: parent
                                    text: root.alertActionLabel
                                    color: root.alertAccentColor
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                }

                                MouseArea {
                                    id: actBtnArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.activateCurrentAlert()
                                }
                            }

                            // Crisp circular close button
                            Rectangle {
                                implicitWidth: 20
                                implicitHeight: 20
                                radius: 10
                                color: closeBtnArea.containsMouse ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.06)

                                StyledText {
                                    anchors.centerIn: parent
                                    text: "×"
                                    color: closeBtnArea.containsMouse ? "#ffffff" : Qt.rgba(1, 1, 1, 0.62)
                                    font.pixelSize: 13
                                    font.weight: Font.Medium
                                }

                                MouseArea {
                                    id: closeBtnArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.dismissAlert()
                                }
                            }
                        }

                        StyledText {
                            Layout.fillWidth: true
                            text: root.alertSummary
                            color: "#f5f6fa"
                            font.pixelSize: 14
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        StyledText {
                            Layout.fillWidth: true
                            visible: root.alertBody.length > 0
                            text: root.alertBody
                            color: Qt.rgba(0.92, 0.93, 0.97, 0.80)
                            font.pixelSize: 12
                            font.weight: Font.Normal
                            wrapMode: Text.Wrap
                            elide: Text.ElideRight
                            maximumLineCount: 2
                            lineHeight: 1.28
                        }
                    }
                }

                // Delicate inset bottom progress rail
                Item {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 18
                    anchors.rightMargin: 18
                    anchors.bottomMargin: 3
                    height: 2

                    Rectangle {
                        anchors.fill: parent
                        radius: 1
                        color: Qt.rgba(1, 1, 1, 0.06)
                    }

                    Rectangle {
                        anchors.left: parent.left
                        height: 2
                        radius: 1
                        width: parent.width * root.alertRemainRatio
                        color: Theme.withAlpha(root.alertAccentColor, 0.82)
                    }
                }
            }
        }
    }

    // ==================== TRUE iOS / macOS DYNAMIC ISLAND BAR PILL ====================
    // - Playing Music:   [ Waveform + Cover + Live Lyrics (LEFTMOST) ] | [ Clock ] | [ Live WS Ticker ]
    // - Idle Baseline:   [ Clock ] | [ Live WS Ticker (tight spacing) ]
    // - Notifications:   Expand downward below the island as a frosted floating card (never cramps bar!)
    horizontalBarPill: Component {
        Item {
            id: pillFrame

            readonly property bool showMusicSlot: root.musicBarVisible
            readonly property bool showTickerSlot: root.tickerBarVisible
            readonly property bool anyActive: root.showClock || showMusicSlot || showTickerSlot

            readonly property int clockSlotW: root.showClock ? 108 : 0
            readonly property int musicSlotW: showMusicSlot ? (root.showVisualizer ? 222 : 200) : 0
            // Auto-fit width for 1..5 coins (quantized to 16px steps to avoid horizontal jitter on price ticks)
            readonly property int maxTickerW: showMusicSlot ? 420 : 520
            readonly property int tickerSlotW: {
                if (!showTickerSlot) return 0
                const measured = Math.ceil(tickerRow.implicitWidth) + 6
                const quantized = Math.ceil(measured / 16) * 16
                return Math.min(maxTickerW, Math.max(88, quantized))
            }
            readonly property int sepLeftW: (showMusicSlot && (root.showClock || showTickerSlot)) ? 12 : 0
            readonly property int sepRightW: (root.showClock && showTickerSlot) ? 12 : 0
            readonly property int fallbackW: anyActive ? 0 : 40

            implicitWidth: Math.max(48, clockSlotW + sepLeftW + sepRightW + musicSlotW + tickerSlotW + fallbackW + 10)
            implicitHeight: Math.max(22, root.widgetThickness - 6)
            clip: true

            Behavior on implicitWidth {
                NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
            }

            Row {
                anchors.centerIn: parent
                spacing: 0

                // Fallback anchor if user turns everything OFF
                Item {
                    visible: !pillFrame.anyActive
                    width: visible ? 40 : 0
                    height: 22
                    StyledText {
                        anchors.centerIn: parent
                        text: "灵动岛"
                        color: Theme.surfaceVariantText
                        font.pixelSize: 11
                    }
                }

                // LEFTMOST: Active Music + Live Lyrics (Waveform leftmost -> Cover -> Lyrics)
                Item {
                    visible: pillFrame.showMusicSlot
                    width: visible ? (root.showVisualizer ? 222 : 200) : 0
                    height: 22

                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        spacing: 6

                        Item {
                            visible: root.showVisualizer
                            width: visible ? 14 : 0
                            height: 20
                            anchors.verticalCenter: parent.verticalCenter

                            Row {
                                anchors.centerIn: parent
                                spacing: 2.5

                                Repeater {
                                    model: 3
                                    Rectangle {
                                        required property int index
                                        width: 2.2
                                        radius: 1.1
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: Theme.primary
                                        height: 4 + 8 * (0.5 + 0.5 * Math.sin(root.wavePhase * (1.0 + index * 0.35) + index * 1.9))
                                    }
                                }
                            }
                        }

                        Rectangle {
                            width: 20
                            height: 20
                            radius: 5
                            anchors.verticalCenter: parent.verticalCenter
                            color: Theme.withAlpha(Theme.primary, 0.18)
                            border.width: 1
                            border.color: Theme.withAlpha(Theme.surfaceText, 0.10)
                            clip: true

                            Image {
                                anchors.fill: parent
                                source: root.trackArt
                                fillMode: Image.PreserveAspectCrop
                                visible: status === Image.Ready
                                asynchronous: true
                            }

                            Row {
                                anchors.centerIn: parent
                                spacing: 2
                                visible: root.trackArt.length === 0
                                Rectangle { width: 2; height: 6; radius: 1; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                                Rectangle { width: 2; height: 10; radius: 1; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                                Rectangle { width: 2; height: 7; radius: 1; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                            }
                        }

                        Item {
                            id: lyricViewport
                            width: 174
                            height: 20
                            anchors.verticalCenter: parent.verticalCenter
                            clip: true

                            TextMetrics {
                                id: pillMetrics
                                font: pillLyricText.font
                                text: root.pillMusicText
                            }

                            readonly property real overflowPx: Math.max(0, Math.ceil(pillMetrics.advanceWidth) - width + 4)

                            StyledText {
                                id: pillLyricText
                                y: Math.round((parent.height - height) / 2)
                                x: 0
                                text: root.pillMusicText
                                color: (root.showLyrics && root.currentLyricText.length > 0) ? Theme.primary : Theme.widgetTextColor
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                maximumLineCount: 1

                                SequentialAnimation on x {
                                    id: marqueeAnim
                                    running: root.surfaceLive && pillFrame.showMusicSlot && lyricViewport.overflowPx > 4
                                    loops: Animation.Infinite
                                    PropertyAction { value: 0 }
                                    PauseAnimation { duration: 1300 }
                                    NumberAnimation {
                                        to: -lyricViewport.overflowPx
                                        duration: Math.max(1800, lyricViewport.overflowPx * 28)
                                        easing.type: Easing.Linear
                                    }
                                    PauseAnimation { duration: 1100 }
                                    NumberAnimation {
                                        to: 0
                                        duration: 380
                                        easing.type: Easing.OutCubic
                                    }
                                }

                                onTextChanged: {
                                    x = 0
                                    if (root.surfaceLive && pillFrame.showMusicSlot && lyricViewport.overflowPx > 4) {
                                        marqueeAnim.restart()
                                    }
                                }
                            }
                        }
                    }
                }

                // Separator 1: Left (Alert / Music) | Middle (Clock / Ticker)
                Item {
                    visible: pillFrame.sepLeftW > 0
                    width: visible ? 12 : 0
                    height: 22
                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: 11
                        color: Theme.withAlpha(Theme.surfaceText, 0.18)
                    }
                }

                // Clock + Date (Fixed 108px)
                Item {
                    visible: root.showClock
                    width: visible ? 108 : 0
                    height: 22

                    Row {
                        anchors.centerIn: parent
                        spacing: 5

                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.timeShort
                            color: Theme.widgetTextColor
                            font.pixelSize: 13
                            font.weight: Font.Bold
                        }

                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.dateShort
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                        }
                    }
                }

                // Separator 2: Clock | Ticker
                Item {
                    visible: pillFrame.sepRightW > 0
                    width: visible ? 12 : 0
                    height: 22
                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: 11
                        color: Theme.withAlpha(Theme.surfaceText, 0.18)
                    }
                }

                // ALWAYS-ON MINIMAL WS TICKER (Auto-fits 1..4/5 coins with tight 10px spacing; wheel scrolls if >maxVisible)
                Item {
                    visible: pillFrame.showTickerSlot
                    width: visible ? pillFrame.tickerSlotW : 0
                    height: 22
                    clip: true

                    WheelHandler {
                        enabled: root.tickerSymbols.length > root.tickerVisibleCount
                        onWheel: event => {
                            const delta = event.angleDelta.y > 0 ? -1 : 1
                            const len = Math.max(1, root.tickerSymbols.length)
                            root.tickerCycleIdx = (root.tickerCycleIdx + delta + len) % len
                        }
                    }

                    Row {
                        id: tickerRow
                        anchors.centerIn: parent
                        spacing: 10

                        Repeater {
                            model: root.barTickerPairs

                            Row {
                                required property var modelData
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 4

                                StyledText {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.label
                                    color: Theme.surfaceVariantText
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    maximumLineCount: 1
                                }

                                StyledText {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.price
                                    color: root.tickerOk ? Theme.widgetTextColor : Theme.surfaceVariantText
                                    font.pixelSize: 12
                                    font.weight: Font.DemiBold
                                    maximumLineCount: 1
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ==================== EXPANDED POPOUT (KISS · 432x516) ====================
    popoutWidth: 432
    popoutHeight: 516

    popoutContent: Component {
        PopoutComponent {
            id: popoutContainer
            headerText: ""
            showCloseButton: false

            Item {
                width: parent.width
                height: 498

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 10

                    // Top Segmented Control
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        radius: 10
                        color: Theme.withAlpha(Theme.surfaceText, 0.05)
                        border.width: 1
                        border.color: Theme.withAlpha(Theme.surfaceText, 0.08)

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: 3
                            spacing: 3

                            Repeater {
                                model: [
                                    { label: "音乐", idx: 0 },
                                    { label: "消息", idx: 4 },
                                    { label: "行情", idx: 1 },
                                    { label: "日历", idx: 2 },
                                    { label: "开关", idx: 3 }
                                ]

                                Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    radius: 7
                                    color: root.mainTab === modelData.idx ? Theme.withAlpha(Theme.surfaceText, 0.13) : "transparent"

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 4

                                        StyledText {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData.label
                                            color: root.mainTab === modelData.idx ? Theme.surfaceText : Theme.surfaceVariantText
                                            font.pixelSize: 12
                                            font.weight: root.mainTab === modelData.idx ? Font.DemiBold : Font.Normal
                                        }

                                        StyledText {
                                            visible: modelData.idx === 4 && root.unreadMessageCount > 0
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: String(root.unreadMessageCount)
                                            color: Theme.primary
                                            font.pixelSize: 10
                                            font.weight: Font.Bold
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.mainTab = modelData.idx
                                            if (modelData.idx === 1) root.pushWorkerConfig()
                                            if (modelData.idx === 4) {
                                                root.seedHistoryFromDMS()
                                                root.unreadMessageCount = 0
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ==================== TAB 4: 消息（最近消息历史，防错过） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 4
                        spacing: 8

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            StyledText {
                                text: "最近消息"
                                color: Theme.surfaceText
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                            }

                            StyledText {
                                text: root.filteredRecentMessages.length + " 条"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 10
                            }

                            Item { Layout.fillWidth: true }

                            Repeater {
                                model: [
                                    { key: "all", label: "全部" },
                                    { key: "chat", label: "聊天" },
                                    { key: "market", label: "行情" },
                                    { key: "other", label: "其他" }
                                ]

                                Rectangle {
                                    required property var modelData
                                    readonly property bool activeFilter: root.messageFilter === modelData.key
                                    implicitWidth: filterLbl.implicitWidth + 12
                                    implicitHeight: 22
                                    radius: 6
                                    color: activeFilter ? Theme.withAlpha(Theme.primary, 0.20) : Theme.withAlpha(Theme.surfaceText, 0.05)
                                    border.width: 1
                                    border.color: activeFilter ? Theme.withAlpha(Theme.primary, 0.45) : Theme.withAlpha(Theme.surfaceText, 0.07)

                                    StyledText {
                                        id: filterLbl
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: activeFilter ? Theme.primary : Theme.surfaceVariantText
                                        font.pixelSize: 10
                                        font.weight: activeFilter ? Font.DemiBold : Font.Normal
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.messageFilter = modelData.key
                                    }
                                }
                            }

                            Rectangle {
                                visible: root.recentMessages.length > 0
                                implicitWidth: clearLbl.implicitWidth + 12
                                implicitHeight: 22
                                radius: 6
                                color: clearMa.containsMouse ? Theme.withAlpha("#ff453a", 0.20) : Theme.withAlpha(Theme.surfaceText, 0.05)

                                StyledText {
                                    id: clearLbl
                                    anchors.centerIn: parent
                                    text: "清空"
                                    color: clearMa.containsMouse ? "#ff453a" : Theme.surfaceVariantText
                                    font.pixelSize: 10
                                }

                                MouseArea {
                                    id: clearMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.clearRecentMessages()
                                }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true

                            ListView {
                                id: recentMsgList
                                anchors.fill: parent
                                spacing: 7
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                model: root.filteredRecentMessages

                                delegate: Rectangle {
                                    id: msgCard
                                    required property var modelData
                                    readonly property bool isVecIcon: String(modelData.icon || "").startsWith("material:")
                                    readonly property color cardAccent: {
                                        if (modelData.kind === "up") return "#30d158"
                                        if (modelData.kind === "down") return "#ff453a"
                                        if (modelData.accent && modelData.accent !== "transparent") return modelData.accent
                                        return Theme.primary
                                    }
                                    readonly property bool isExpanded: root.expandedMsgId === modelData.id

                                    width: recentMsgList.width
                                    height: Math.max(58, msgRow.implicitHeight + 16)
                                    radius: 12
                                    color: msgCardHover.hovered
                                        ? Theme.withAlpha(Theme.surfaceText, 0.08)
                                        : Theme.withAlpha(Theme.surfaceText, 0.045)
                                    border.width: 1
                                    border.color: msgCardHover.hovered
                                        ? Theme.withAlpha(cardAccent, 0.34)
                                        : Theme.withAlpha(Theme.surfaceText, 0.07)

                                    HoverHandler { id: msgCardHover }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (modelData.source === "market") {
                                                root.mainTab = 1
                                                root.pushWorkerConfig()
                                            } else {
                                                root.expandedMsgId = (root.expandedMsgId === modelData.id) ? "" : modelData.id
                                            }
                                        }
                                    }

                                    RowLayout {
                                        id: msgRow
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 10
                                        anchors.rightMargin: 10
                                        spacing: 10

                                        Rectangle {
                                            Layout.preferredWidth: 34
                                            Layout.preferredHeight: 34
                                            Layout.alignment: Qt.AlignTop
                                            Layout.topMargin: 2
                                            radius: 9
                                            color: (histAvatarImg.status === Image.Ready || !msgCard.isVecIcon)
                                                ? Theme.withAlpha(Theme.surfaceText, 0.04)
                                                : Theme.withAlpha(msgCard.cardAccent, 0.18)
                                            border.width: 1
                                            border.color: Theme.withAlpha(Theme.surfaceText, 0.08)
                                            clip: true

                                            Image {
                                                id: histAvatarImg
                                                anchors.fill: parent
                                                source: modelData.image || ""
                                                fillMode: Image.PreserveAspectCrop
                                                smooth: true
                                                mipmap: true
                                                asynchronous: true
                                                visible: (modelData.image || "").length > 0 && status === Image.Ready
                                            }

                                            AppIconRenderer {
                                                anchors.centerIn: parent
                                                width: msgCard.isVecIcon ? 20 : 26
                                                height: width
                                                visible: histAvatarImg.status !== Image.Ready
                                                iconValue: modelData.icon || "material:notifications"
                                                iconSize: msgCard.isVecIcon ? 20 : 26
                                                iconColor: msgCard.cardAccent
                                                materialIconSizeAdjustment: 2
                                                fallbackText: (modelData.app || "N").charAt(0).toUpperCase()
                                                fallbackBackgroundColor: Theme.withAlpha(msgCard.cardAccent, 0.20)
                                                fallbackTextColor: msgCard.cardAccent
                                                fallbackRadius: 8
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 5

                                                StyledText {
                                                    text: modelData.app || "通知"
                                                    color: (modelData.kind === "up" || modelData.kind === "down" || (modelData.accent && modelData.accent !== "transparent"))
                                                        ? msgCard.cardAccent
                                                        : Theme.surfaceVariantText
                                                    font.pixelSize: 11
                                                    font.weight: Font.Bold
                                                    maximumLineCount: 1
                                                    elide: Text.ElideRight
                                                }

                                                Rectangle {
                                                    visible: (modelData.badge || "").length > 0
                                                    implicitWidth: histBadgeLbl.implicitWidth + 8
                                                    implicitHeight: 15
                                                    radius: 4
                                                    color: Theme.withAlpha(msgCard.cardAccent, 0.18)

                                                    StyledText {
                                                        id: histBadgeLbl
                                                        anchors.centerIn: parent
                                                        text: modelData.badge || ""
                                                        color: msgCard.cardAccent
                                                        font.pixelSize: 9
                                                        font.weight: Font.Bold
                                                    }
                                                }

                                                Item { Layout.fillWidth: true }

                                                StyledText {
                                                    text: root.formatHistoryTime(modelData.tsMs)
                                                    color: Theme.withAlpha(Theme.surfaceVariantText, 0.78)
                                                    font.pixelSize: 10
                                                }

                                                Rectangle {
                                                    visible: msgCardHover.hovered
                                                    implicitWidth: 16
                                                    implicitHeight: 16
                                                    radius: 8
                                                    color: delMsgMa.containsMouse ? Theme.withAlpha("#ff453a", 0.24) : Theme.withAlpha(Theme.surfaceText, 0.08)

                                                    StyledText {
                                                        anchors.centerIn: parent
                                                        text: "×"
                                                        color: delMsgMa.containsMouse ? "#ff453a" : Theme.surfaceVariantText
                                                        font.pixelSize: 11
                                                    }

                                                    MouseArea {
                                                        id: delMsgMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: root.removeRecentMessage(modelData.id)
                                                    }
                                                }
                                            }

                                            StyledText {
                                                Layout.fillWidth: true
                                                text: modelData.summary || ""
                                                color: Theme.surfaceText
                                                font.pixelSize: 12
                                                font.weight: Font.DemiBold
                                                maximumLineCount: 1
                                                elide: Text.ElideRight
                                            }

                                            StyledText {
                                                Layout.fillWidth: true
                                                visible: (modelData.body || "").length > 0
                                                text: modelData.body || ""
                                                color: Theme.withAlpha(Theme.surfaceText, 0.72)
                                                font.pixelSize: 11
                                                wrapMode: Text.Wrap
                                                elide: Text.ElideRight
                                                maximumLineCount: msgCard.isExpanded ? 8 : 2
                                                lineHeight: 1.25
                                            }
                                        }
                                    }
                                }
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 4
                                visible: root.filteredRecentMessages.length === 0

                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: "暂无最近消息"
                                    color: Theme.surfaceVariantText
                                    font.pixelSize: 13
                                    font.weight: Font.Medium
                                }

                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: "微信、Telegram、行情异动与系统通知会自动保存在这里"
                                    color: Theme.withAlpha(Theme.surfaceVariantText, 0.72)
                                    font.pixelSize: 11
                                }
                            }
                        }
                    }

                    // ==================== TAB 0: 音乐（播控 + 循环模式 + 喜欢 + 歌单 + 歌词 + 账号） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 0
                        spacing: 9

                        // Now Playing Card (with Like, Loop Mode, Seekable Progress, Prev/Play/Next)
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 104
                            radius: 12
                            color: Theme.withAlpha(Theme.surfaceText, 0.05)
                            border.width: 1
                            border.color: Theme.withAlpha(Theme.surfaceText, 0.08)

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 7

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10

                                    Rectangle {
                                        Layout.preferredWidth: 46
                                        Layout.preferredHeight: 46
                                        radius: 8
                                        color: Theme.withAlpha(Theme.primary, 0.16)
                                        border.width: 1
                                        border.color: Theme.withAlpha(Theme.surfaceText, 0.10)
                                        clip: true

                                        Image {
                                            anchors.fill: parent
                                            source: root.trackArt
                                            fillMode: Image.PreserveAspectCrop
                                            visible: status === Image.Ready
                                            asynchronous: true
                                        }
                                        Row {
                                            anchors.centerIn: parent
                                            spacing: 3
                                            visible: root.trackArt.length === 0
                                            Rectangle { width: 3; height: 10; radius: 1.5; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                                            Rectangle { width: 3; height: 18; radius: 1.5; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                                            Rectangle { width: 3; height: 12; radius: 1.5; anchors.verticalCenter: parent.verticalCenter; color: Theme.primary }
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 4

                                            StyledText {
                                                Layout.fillWidth: true
                                                text: root.hasTrack ? root.trackTitle : "未在播放"
                                                color: Theme.surfaceText
                                                font.pixelSize: 13
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                            }

                                            // Like current playing qqm track directly
                                            Rectangle {
                                                visible: root.useQqmSource && root.currentQqmTrack !== null
                                                Layout.preferredWidth: 24
                                                Layout.preferredHeight: 24
                                                radius: 12
                                                color: curLikeMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"

                                                StyledText {
                                                    anchors.centerIn: parent
                                                    text: (root.currentQqmTrack && root.isTrackLiked(root.currentQqmTrack.id)) ? "♥" : "♡"
                                                    color: (root.currentQqmTrack && root.isTrackLiked(root.currentQqmTrack.id)) ? "#ff453a" : Theme.surfaceVariantText
                                                    font.pixelSize: 13
                                                }
                                                MouseArea {
                                                    id: curLikeMa
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.toggleLikeTrack(root.currentQqmTrack)
                                                }
                                            }
                                        }

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: root.currentLyricText.length > 0
                                                ? root.currentLyricText
                                                : (root.trackArtist.length > 0 ? root.trackArtist : "播放时自动出现在灵动岛最左侧")
                                            color: root.currentLyricText.length > 0 ? Theme.primary : Theme.surfaceVariantText
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }
                                    }

                                    // Transport Controls: Loop Mode + Prev + Play/Pause + Next
                                    Row {
                                        spacing: 3

                                        Rectangle {
                                            width: 34; height: 26; radius: 7
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: modeMa.containsMouse ? Theme.withAlpha(Theme.primary, 0.24) : Theme.withAlpha(Theme.surfaceText, 0.08)
                                            StyledText {
                                                anchors.centerIn: parent
                                                text: root.playModeShort
                                                color: Theme.primary
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                            }
                                            MouseArea {
                                                id: modeMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.cyclePlayMode()
                                            }
                                        }

                                        Rectangle {
                                            width: 26; height: 28; radius: 13
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: prevMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"
                                            StyledText { anchors.centerIn: parent; text: "‹"; font.pixelSize: 18; color: Theme.surfaceText }
                                            MouseArea { id: prevMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.mediaAction("prev") }
                                        }

                                        Rectangle {
                                            width: 30; height: 30; radius: 15
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: Theme.primary
                                            Row {
                                                anchors.centerIn: parent
                                                spacing: 3
                                                visible: root.isPlaying
                                                Rectangle { width: 2.5; height: 10; radius: 1; color: Theme.primaryText }
                                                Rectangle { width: 2.5; height: 10; radius: 1; color: Theme.primaryText }
                                            }
                                            Canvas {
                                                anchors.centerIn: parent
                                                width: 10; height: 12
                                                visible: !root.isPlaying
                                                onPaint: {
                                                    var ctx = getContext("2d")
                                                    ctx.clearRect(0, 0, width, height)
                                                    ctx.fillStyle = Theme.primaryText
                                                    ctx.beginPath()
                                                    ctx.moveTo(2, 1)
                                                    ctx.lineTo(10, 6)
                                                    ctx.lineTo(2, 11)
                                                    ctx.closePath()
                                                    ctx.fill()
                                                }
                                            }
                                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.mediaAction("toggle") }
                                        }

                                        Rectangle {
                                            width: 26; height: 28; radius: 13
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: nextMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"
                                            StyledText { anchors.centerIn: parent; text: "›"; font.pixelSize: 18; color: Theme.surfaceText }
                                            MouseArea { id: nextMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.mediaAction("next") }
                                        }
                                    }
                                }

                                // Clickable Seek Progress Bar + Time & Mode Status
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3

                                    Item {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 10

                                        Rectangle {
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width
                                            height: 4
                                            radius: 2
                                            color: Theme.withAlpha(Theme.surfaceText, 0.10)

                                            Rectangle {
                                                width: parent.width * root.trackProgress
                                                height: parent.height
                                                radius: 2
                                                color: Theme.primary
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: mouse => root.seekToRatio(mouse.x / Math.max(1, width))
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        StyledText {
                                            text: root.fmtMs(root.trackPosMs)
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 9
                                        }
                                        Item { Layout.fillWidth: true }
                                        StyledText {
                                            text: root.playModeLabel
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 9
                                        }
                                        Item { Layout.fillWidth: true }
                                        StyledText {
                                            text: root.fmtMs(root.trackDurMs)
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 9
                                        }
                                    }
                                }
                            }
                        }

                        // Search Bar
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 34
                            radius: 10
                            color: Theme.withAlpha(Theme.surfaceText, 0.06)
                            border.width: 1
                            border.color: searchInput.activeFocus ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.10)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 6
                                spacing: 6

                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    TextInput {
                                        id: searchInput
                                        anchors.fill: parent
                                        verticalAlignment: TextInput.AlignVCenter
                                        color: Theme.surfaceText
                                        selectionColor: Theme.primary
                                        font.pixelSize: 12
                                        clip: true
                                        text: root.searchQuery
                                        onAccepted: root.doSearch(text)
                                    }

                                    StyledText {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "搜索歌曲或歌手，回车确认"
                                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.72)
                                        font.pixelSize: 12
                                        visible: searchInput.text.length === 0
                                    }
                                }

                                Rectangle {
                                    Layout.preferredWidth: 44
                                    Layout.preferredHeight: 24
                                    radius: 7
                                    color: Theme.withAlpha(Theme.primary, 0.18)
                                    StyledText {
                                        anchors.centerIn: parent
                                        text: "搜索"
                                        color: Theme.primary
                                        font.pixelSize: 11
                                        font.weight: Font.DemiBold
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.doSearch(searchInput.text)
                                    }
                                }
                            }
                        }

                        // 5 Clean Sub-tabs: 搜索 / 我喜欢 / 歌单 / 台词 / 账号
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 5

                            Repeater {
                                model: [
                                    { label: "搜索", idx: 0 },
                                    { label: "我喜欢", idx: 1 },
                                    { label: "歌单", idx: 2 },
                                    { label: "台词", idx: 3 },
                                    { label: root.loggedIn ? "已登录" : "账号", idx: 4 }
                                ]
                                Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 26
                                    radius: 7
                                    color: root.musicSubTab === modelData.idx ? Theme.withAlpha(Theme.primary, 0.18) : "transparent"
                                    border.width: 1
                                    border.color: root.musicSubTab === modelData.idx ? Theme.withAlpha(Theme.primary, 0.42) : Theme.withAlpha(Theme.surfaceText, 0.08)

                                    StyledText {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: root.musicSubTab === modelData.idx ? Theme.primary : Theme.surfaceVariantText
                                        font.pixelSize: 11
                                        font.weight: root.musicSubTab === modelData.idx ? Font.DemiBold : Font.Normal
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.musicSubTab = modelData.idx
                                            if (modelData.idx === 1) root.loadLiked()
                                            if (modelData.idx === 2) root.loadPlaylists()
                                            if (modelData.idx === 4) root.refreshAccount()
                                        }
                                    }
                                }
                            }
                        }

                        // Sub-tab 0 & 1: Search / Liked Track List
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 0 || root.musicSubTab === 1

                            readonly property var activeList: root.musicSubTab === 0 ? root.searchResults : root.likedTracks

                            ListView {
                                id: trackListView
                                anchors.fill: parent
                                clip: true
                                spacing: 4
                                model: parent.activeList

                                delegate: Rectangle {
                                    required property var modelData
                                    required property int index
                                    width: trackListView.width
                                    height: 44
                                    radius: 9
                                    color: rowMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.08) : Theme.withAlpha(Theme.surfaceText, 0.03)

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        anchors.rightMargin: 8
                                        spacing: 8

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1

                                            StyledText {
                                                Layout.fillWidth: true
                                                text: modelData.name || ""
                                                color: (root.currentQqmTrack && root.currentQqmTrack.mid === modelData.mid) ? Theme.primary : Theme.surfaceText
                                                font.pixelSize: 12
                                                font.weight: Font.Medium
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: [modelData.singers || modelData.singer || "", modelData.album || ""].filter(Boolean).join(" · ")
                                                color: Theme.surfaceVariantText
                                                font.pixelSize: 10
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                            }
                                        }

                                        Rectangle {
                                            Layout.preferredWidth: 28
                                            Layout.preferredHeight: 28
                                            radius: 14
                                            color: likeMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"

                                            StyledText {
                                                anchors.centerIn: parent
                                                text: root.isTrackLiked(modelData.id) ? "♥" : "♡"
                                                color: root.isTrackLiked(modelData.id) ? "#ff453a" : Theme.surfaceVariantText
                                                font.pixelSize: 13
                                            }
                                            MouseArea {
                                                id: likeMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.toggleLikeTrack(modelData)
                                            }
                                        }
                                    }

                                    MouseArea {
                                        id: rowMa
                                        anchors.fill: parent
                                        anchors.rightMargin: 36
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.playFromList(root.musicSubTab === 0 ? root.searchResults : root.likedTracks, index)
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: parent.activeList.length === 0
                                text: root.loading ? "加载中..." : (root.statusMsg.length > 0 ? root.statusMsg : (root.musicSubTab === 0 ? "输入关键词搜索 QQ 音乐" : "登录后显示「我喜欢」歌单"))
                                color: Theme.surfaceVariantText
                                font.pixelSize: 12
                            }
                        }

                        // Sub-tab 2: Playlists (猜你喜欢 + 自建歌单 + 收藏歌单 + 歌单详情)
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 2
                            spacing: 6

                            // Playlist Overview
                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: root.openedPlaylist === null

                                ListView {
                                    id: plListView
                                    anchors.fill: parent
                                    clip: true
                                    spacing: 5
                                    model: {
                                        const arr = [{ id: 0, title: "猜你喜欢 · 每日推荐", song_count: 0, cover: "", kind: "recommend", isRecommend: true }]
                                        for (let i = 0; i < root.userPlaylists.length; i++) arr.push(root.userPlaylists[i])
                                        return arr
                                    }

                                    delegate: Rectangle {
                                        required property var modelData
                                        width: plListView.width
                                        height: 46
                                        radius: 9
                                        color: plMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.08) : Theme.withAlpha(Theme.surfaceText, 0.03)

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 8
                                            anchors.rightMargin: 10
                                            spacing: 10

                                            Rectangle {
                                                Layout.preferredWidth: 32
                                                Layout.preferredHeight: 32
                                                radius: 7
                                                color: Theme.withAlpha(Theme.primary, 0.16)
                                                clip: true

                                                Image {
                                                    anchors.fill: parent
                                                    source: modelData.cover || ""
                                                    fillMode: Image.PreserveAspectCrop
                                                    visible: status === Image.Ready
                                                    asynchronous: true
                                                }
                                                StyledText {
                                                    anchors.centerIn: parent
                                                    visible: !(modelData.cover && modelData.cover.length > 0)
                                                    text: modelData.isRecommend ? "荐" : "单"
                                                    color: Theme.primary
                                                    font.pixelSize: 12
                                                    font.weight: Font.DemiBold
                                                }
                                            }

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 1
                                                StyledText {
                                                    Layout.fillWidth: true
                                                    text: modelData.title || ""
                                                    color: Theme.surfaceText
                                                    font.pixelSize: 12
                                                    font.weight: Font.Medium
                                                    elide: Text.ElideRight
                                                }
                                                StyledText {
                                                    text: modelData.isRecommend
                                                        ? "个性化推荐歌单"
                                                        : ((modelData.kind === "fav" ? "收藏歌单" : "自建歌单") + (modelData.song_count > 0 ? (" · " + modelData.song_count + " 首") : ""))
                                                    color: Theme.surfaceVariantText
                                                    font.pixelSize: 10
                                                }
                                            }

                                            StyledText {
                                                text: "›"
                                                color: Theme.surfaceVariantText
                                                font.pixelSize: 16
                                            }
                                        }

                                        MouseArea {
                                            id: plMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.openPlaylist(modelData)
                                        }
                                    }
                                }
                            }

                            // Opened Playlist Track View
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: root.openedPlaylist !== null
                                spacing: 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Rectangle {
                                        Layout.preferredWidth: 46
                                        Layout.preferredHeight: 24
                                        radius: 6
                                        color: Theme.withAlpha(Theme.surfaceText, 0.08)
                                        StyledText { anchors.centerIn: parent; text: "‹ 返回"; color: Theme.surfaceText; font.pixelSize: 11 }
                                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.openedPlaylist = null }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: root.openedPlaylist ? root.openedPlaylist.title : ""
                                        color: Theme.surfaceText
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        visible: root.playlistTracks.length > 0
                                        Layout.preferredWidth: 56
                                        Layout.preferredHeight: 24
                                        radius: 6
                                        color: Theme.withAlpha(Theme.primary, 0.20)
                                        StyledText { anchors.centerIn: parent; text: "播放全部"; color: Theme.primary; font.pixelSize: 10; font.weight: Font.DemiBold }
                                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.playFromList(root.playlistTracks, 0) }
                                    }
                                }

                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    ListView {
                                        id: plTrackView
                                        anchors.fill: parent
                                        clip: true
                                        spacing: 4
                                        model: root.playlistTracks

                                        delegate: Rectangle {
                                            required property var modelData
                                            required property int index
                                            width: plTrackView.width
                                            height: 42
                                            radius: 9
                                            color: pltMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.08) : Theme.withAlpha(Theme.surfaceText, 0.03)

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 8
                                                spacing: 8

                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 1
                                                    StyledText {
                                                        Layout.fillWidth: true
                                                        text: modelData.name || ""
                                                        color: (root.currentQqmTrack && root.currentQqmTrack.mid === modelData.mid) ? Theme.primary : Theme.surfaceText
                                                        font.pixelSize: 12
                                                        font.weight: Font.Medium
                                                        elide: Text.ElideRight
                                                    }
                                                    StyledText {
                                                        Layout.fillWidth: true
                                                        text: [modelData.singers || modelData.singer || "", modelData.album || ""].filter(Boolean).join(" · ")
                                                        color: Theme.surfaceVariantText
                                                        font.pixelSize: 10
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                Rectangle {
                                                    Layout.preferredWidth: 28
                                                    Layout.preferredHeight: 28
                                                    radius: 14
                                                    color: pltLikeMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"
                                                    StyledText {
                                                        anchors.centerIn: parent
                                                        text: root.isTrackLiked(modelData.id) ? "♥" : "♡"
                                                        color: root.isTrackLiked(modelData.id) ? "#ff453a" : Theme.surfaceVariantText
                                                        font.pixelSize: 13
                                                    }
                                                    MouseArea {
                                                        id: pltLikeMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: root.toggleLikeTrack(modelData)
                                                    }
                                                }
                                            }

                                            MouseArea {
                                                id: pltMa
                                                anchors.fill: parent
                                                anchors.rightMargin: 36
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.playFromList(root.playlistTracks, index)
                                            }
                                        }
                                    }

                                    StyledText {
                                        anchors.centerIn: parent
                                        visible: root.playlistTracks.length === 0
                                        text: root.loading ? "加载歌单歌曲..." : (root.statusMsg || "歌单为空")
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 12
                                    }
                                }
                            }
                        }

                        // Sub-tab 3: Full Synced Lyrics
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 3

                            ListView {
                                id: lyricListView
                                anchors.fill: parent
                                clip: true
                                spacing: 7
                                model: root.lyricLines
                                currentIndex: root.currentLyricIdx
                                highlightMoveDuration: 260

                                onCurrentIndexChanged: {
                                    if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Center)
                                }

                                delegate: StyledText {
                                    required property var modelData
                                    required property int index
                                    width: lyricListView.width
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                    text: modelData.text || ""
                                    color: index === root.currentLyricIdx ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.45)
                                    font.pixelSize: index === root.currentLyricIdx ? 14 : 12
                                    font.weight: index === root.currentLyricIdx ? Font.DemiBold : Font.Normal
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.lyricLines.length === 0
                                text: root.hasTrack ? "暂无同步台词" : "播放歌曲后自动同步台词"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 12
                            }
                        }

                        // Sub-tab 4: Account & QR Login
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 4
                            spacing: 10

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 46
                                radius: 10
                                color: Theme.withAlpha(Theme.surfaceText, 0.05)

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.margins: 10

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: root.loggedIn ? ("已登录 · ID " + root.musicid) : "未登录 QQ 音乐"
                                        color: Theme.surfaceText
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }

                                    Rectangle {
                                        visible: root.loggedIn
                                        Layout.preferredWidth: 52
                                        Layout.preferredHeight: 26
                                        radius: 7
                                        color: Theme.withAlpha("#ff453a", 0.16)
                                        StyledText { anchors.centerIn: parent; text: "退出"; color: "#ff453a"; font.pixelSize: 11; font.weight: Font.DemiBold }
                                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.logout() }
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 34
                                    radius: 9
                                    color: Theme.withAlpha(Theme.primary, 0.16)
                                    border.width: 1
                                    border.color: Theme.withAlpha(Theme.primary, 0.35)
                                    StyledText { anchors.centerIn: parent; text: "QQ 扫码登录"; color: Theme.primary; font.pixelSize: 12; font.weight: Font.DemiBold }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.startQrLogin("qq") }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 34
                                    radius: 9
                                    color: Theme.withAlpha("#30d158", 0.14)
                                    border.width: 1
                                    border.color: Theme.withAlpha("#30d158", 0.35)
                                    StyledText { anchors.centerIn: parent; text: "微信扫码登录"; color: "#30d158"; font.pixelSize: 12; font.weight: Font.DemiBold }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.startQrLogin("wx") }
                                }
                            }

                            Rectangle {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: 148
                                Layout.preferredHeight: 148
                                radius: 12
                                color: "#ffffff"
                                visible: root.qrPath.length > 0
                                Image {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    source: root.qrPath
                                    fillMode: Image.PreserveAspectFit
                                    cache: false
                                }
                            }

                            StyledText {
                                Layout.alignment: Qt.AlignHCenter
                                text: root.qrStatus.length > 0 ? root.qrStatus : "登录后可同步「我喜欢」、自建/收藏歌单并在线收藏"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }

                            Item { Layout.fillHeight: true }
                        }
                    }

                    // ==================== TAB 1: 行情（实时 WS 盯盘 + 异动提醒流） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 1
                        spacing: 9

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            StyledText {
                                text: "顶栏盯盘"
                                color: Theme.surfaceText
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: (root.tickerSource ? root.tickerSource.toUpperCase() : "WS") + (root.tickerUpdatedAt ? (" · " + root.tickerUpdatedAt) : "")
                                color: Theme.surfaceVariantText
                                font.pixelSize: 10
                            }
                            StyledText {
                                text: root.tickerSymbols.length + "/8"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 10
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: ["BTCUSDT", "ETHUSDT", "SOLUSDT", "BNBUSDT", "HYPEUSDT", "DOGEUSDT", "NVDAUSDT", "TSLAUSDT"]

                                Rectangle {
                                    required property string modelData
                                    readonly property bool selected: root.tickerSymbols.indexOf(modelData) >= 0
                                    width: chipLbl.implicitWidth + 16
                                    height: 24
                                    radius: 7
                                    color: selected ? Theme.withAlpha(Theme.primary, 0.22) : Theme.withAlpha(Theme.surfaceText, 0.05)
                                    border.width: 1
                                    border.color: selected ? Theme.withAlpha(Theme.primary, 0.50) : Theme.withAlpha(Theme.surfaceText, 0.08)

                                    StyledText {
                                        id: chipLbl
                                        anchors.centerIn: parent
                                        text: root.shortSym(modelData)
                                        color: selected ? Theme.primary : Theme.surfaceVariantText
                                        font.pixelSize: 11
                                        font.weight: selected ? Font.DemiBold : Font.Normal
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.toggleWatchSymbol(modelData)
                                    }
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 32
                            radius: 9
                            color: Theme.withAlpha(Theme.surfaceText, 0.06)
                            border.width: 1
                            border.color: symInput.activeFocus ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.09)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 6
                                spacing: 6

                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    TextInput {
                                        id: symInput
                                        anchors.fill: parent
                                        verticalAlignment: TextInput.AlignVCenter
                                        color: Theme.surfaceText
                                        selectionColor: Theme.primary
                                        font.pixelSize: 11
                                        clip: true
                                        onAccepted: {
                                            if (root.addWatchSymbol(text)) text = ""
                                        }
                                    }

                                    StyledText {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "自定义交易对，如 SUI / XAUUSDT，回车添加"
                                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.72)
                                        font.pixelSize: 11
                                        visible: symInput.text.length === 0
                                    }
                                }

                                Rectangle {
                                    Layout.preferredWidth: 42
                                    Layout.preferredHeight: 22
                                    radius: 6
                                    color: Theme.withAlpha(Theme.primary, 0.18)
                                    StyledText { anchors.centerIn: parent; text: "添加"; color: Theme.primary; font.pixelSize: 10; font.weight: Font.DemiBold }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (root.addWatchSymbol(symInput.text)) symInput.text = ""
                                        }
                                    }
                                }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.min(116, Math.max(38, root.tickerSymbols.length * 36))

                            ListView {
                                id: watchListView
                                anchors.fill: parent
                                clip: true
                                spacing: 4
                                model: root.tickerSymbols

                                delegate: Rectangle {
                                    required property string modelData
                                    width: watchListView.width
                                    height: 32
                                    radius: 8
                                    color: Theme.withAlpha(Theme.surfaceText, 0.04)

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        anchors.rightMargin: 8
                                        spacing: 8

                                        StyledText {
                                            text: root.shortSym(modelData)
                                            color: Theme.surfaceText
                                            font.pixelSize: 12
                                            font.weight: Font.DemiBold
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: modelData
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 10
                                        }
                                        StyledText {
                                            text: root.tickerOk ? root.formatPrice(root.tickerPrices[modelData], root.tickerRawPrices[modelData]) : "--"
                                            color: Theme.surfaceText
                                            font.pixelSize: 12
                                            font.weight: Font.Bold
                                        }
                                        Rectangle {
                                            Layout.preferredWidth: 20
                                            Layout.preferredHeight: 20
                                            radius: 6
                                            color: rmMa.containsMouse ? Theme.withAlpha("#ff453a", 0.20) : "transparent"
                                            StyledText { anchors.centerIn: parent; text: "×"; color: Theme.surfaceVariantText; font.pixelSize: 13 }
                                            MouseArea {
                                                id: rmMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.toggleWatchSymbol(modelData)
                                            }
                                        }
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.tickerSymbols.length === 0
                                text: "点击上方标签选择要常驻顶栏盯盘的交易对"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: Theme.withAlpha(Theme.surfaceText, 0.08)
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1
                                StyledText {
                                    text: "异动提醒 · " + root.kairosStateCn
                                    color: root.kairosIsImpulse ? root.kairosStateColor : Theme.surfaceText
                                    font.pixelSize: 12
                                    font.weight: Font.DemiBold
                                }
                                StyledText {
                                    text: "异动时临时上岛提醒 12 秒，平时不常驻顶栏"
                                    color: Theme.surfaceVariantText
                                    font.pixelSize: 10
                                }
                            }

                            Rectangle {
                                Layout.preferredWidth: 52
                                Layout.preferredHeight: 24
                                radius: 7
                                color: Theme.withAlpha(Theme.surfaceText, 0.09)
                                StyledText { anchors.centerIn: parent; text: "打开"; color: Theme.surfaceText; font.pixelSize: 11; font.weight: Font.DemiBold }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.focusKairosApp() }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            ListView {
                                id: evList
                                anchors.fill: parent
                                clip: true
                                spacing: 5
                                model: root.kairosEvents.slice(0, 5)

                                delegate: Rectangle {
                                    required property var modelData
                                    width: evList.width
                                    height: 44
                                    radius: 9
                                    color: Theme.withAlpha(Theme.surfaceText, 0.04)

                                    readonly property bool isDown: modelData.direction === "DOWN"
                                    readonly property color badgeColor: isDown ? "#ff453a" : "#30d158"

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        anchors.rightMargin: 10
                                        spacing: 8

                                        Rectangle {
                                            Layout.preferredWidth: 36
                                            Layout.preferredHeight: 20
                                            radius: 5
                                            color: Theme.withAlpha(badgeColor, 0.16)
                                            StyledText {
                                                anchors.centerIn: parent
                                                text: isDown ? "下杀" : "上冲"
                                                color: badgeColor
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: (modelData.ts || "") + "  BTC " + (modelData.btc >= 0 ? "+" : "") + Number(modelData.btc || 0).toFixed(2) + "%  ETH " + (modelData.eth >= 0 ? "+" : "") + Number(modelData.eth || 0).toFixed(2) + "%"
                                                color: Theme.surfaceText
                                                font.pixelSize: 11
                                                elide: Text.ElideRight
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: (modelData.leaders && modelData.leaders.length > 0) ? modelData.leaders.join(" / ") : ("Z " + Number(modelData.z60 || 0).toFixed(2))
                                                color: Theme.surfaceVariantText
                                                font.pixelSize: 10
                                                elide: Text.ElideRight
                                            }
                                        }

                                        StyledText {
                                            text: (modelData.ret60 >= 0 ? "+" : "") + Number(modelData.ret60 || 0).toFixed(2) + "%"
                                            color: badgeColor
                                            font.pixelSize: 12
                                            font.weight: Font.Bold
                                        }
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.kairosEvents.length === 0
                                text: "暂无市场异动记录"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }
                        }
                    }

                    // ==================== TAB 2: 日历（阳历 + 农历 + 节气 + 干支生肖） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 2
                        spacing: 10

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 88
                            radius: 12
                            color: Theme.withAlpha(Theme.surfaceText, 0.05)
                            border.width: 1
                            border.color: Theme.withAlpha(Theme.surfaceText, 0.08)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 16
                                anchors.rightMargin: 14
                                spacing: 14

                                StyledText {
                                    text: root.pad2(root.selDay)
                                    color: Theme.surfaceText
                                    font.pixelSize: 40
                                    font.weight: Font.Light
                                }

                                Rectangle {
                                    Layout.preferredWidth: 1
                                    Layout.preferredHeight: 46
                                    color: Theme.withAlpha(Theme.surfaceText, 0.14)
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6

                                        StyledText {
                                            text: "农历 " + root.selectedLunar.fullLunarCn
                                            color: Theme.surfaceText
                                            font.pixelSize: 14
                                            font.weight: Font.DemiBold
                                        }

                                        Rectangle {
                                            visible: root.selectedLunar.festival.length > 0 || root.selectedLunar.term.length > 0
                                            Layout.preferredWidth: tagTxt.implicitWidth + 10
                                            Layout.preferredHeight: 18
                                            radius: 5
                                            color: Theme.withAlpha("#e06c58", 0.20)
                                            StyledText {
                                                id: tagTxt
                                                anchors.centerIn: parent
                                                text: root.selectedLunar.festival || root.selectedLunar.term
                                                color: "#e8826f"
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                            }
                                        }

                                        Item { Layout.fillWidth: true }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: root.selectedLunar.gzYear + root.selectedLunar.zodiac + "年 · " + root.selectedLunar.gzMonth + " · " + root.selectedLunar.weekdayCn
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 11
                                        elide: Text.ElideRight
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: root.selYear + "年" + root.selMonth + "月" + root.selDay + "日" + (root.selectedLunar.nextTerm && root.selectedLunar.nextTerm.name ? ("  ·  距" + root.selectedLunar.nextTerm.name + " " + root.selectedLunar.nextTerm.days + " 天") : "")
                                        color: Theme.withAlpha(Theme.surfaceVariantText, 0.78)
                                        font.pixelSize: 10
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Rectangle {
                                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 7
                                color: pyMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : Theme.withAlpha(Theme.surfaceText, 0.04)
                                StyledText { anchors.centerIn: parent; text: "«"; color: Theme.surfaceVariantText; font.pixelSize: 13 }
                                MouseArea { id: pyMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.calMoveYear(-1) }
                            }

                            Rectangle {
                                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 7
                                color: pmMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : Theme.withAlpha(Theme.surfaceText, 0.04)
                                StyledText { anchors.centerIn: parent; text: "‹"; color: Theme.surfaceText; font.pixelSize: 15 }
                                MouseArea { id: pmMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.calMoveMonth(-1) }
                            }

                            StyledText {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignHCenter
                                text: root.calYear + "年 " + root.calMonth + "月"
                                color: Theme.surfaceText
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                            }

                            Rectangle {
                                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 7
                                color: nmMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : Theme.withAlpha(Theme.surfaceText, 0.04)
                                StyledText { anchors.centerIn: parent; text: "›"; color: Theme.surfaceText; font.pixelSize: 15 }
                                MouseArea { id: nmMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.calMoveMonth(1) }
                            }

                            Rectangle {
                                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 7
                                color: nyMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : Theme.withAlpha(Theme.surfaceText, 0.04)
                                StyledText { anchors.centerIn: parent; text: "»"; color: Theme.surfaceVariantText; font.pixelSize: 13 }
                                MouseArea { id: nyMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.calMoveYear(1) }
                            }

                            Rectangle {
                                Layout.preferredWidth: 42; Layout.preferredHeight: 28; radius: 7
                                color: Theme.withAlpha(Theme.primary, 0.16)
                                StyledText { anchors.centerIn: parent; text: "今天"; color: Theme.primary; font.pixelSize: 11; font.weight: Font.DemiBold }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.calResetToday() }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: 12
                            color: Theme.withAlpha(Theme.surfaceText, 0.04)
                            border.width: 1
                            border.color: Theme.withAlpha(Theme.surfaceText, 0.07)

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 4

                                RowLayout {
                                    Layout.fillWidth: true
                                    Repeater {
                                        model: ["一", "二", "三", "四", "五", "六", "日"]
                                        StyledText {
                                            required property string modelData
                                            required property int index
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignHCenter
                                            text: modelData
                                            color: index >= 5 ? Theme.withAlpha("#e8826f", 0.85) : Theme.surfaceVariantText
                                            font.pixelSize: 11
                                            font.weight: Font.Medium
                                        }
                                    }
                                }

                                GridLayout {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    columns: 7
                                    columnSpacing: 3
                                    rowSpacing: 3

                                    Repeater {
                                        model: root.calGrid

                                        Rectangle {
                                            required property var modelData
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            radius: 8

                                            readonly property bool isToday: modelData.solarYear === root.nowDate.getFullYear()
                                                && modelData.solarMonth === (root.nowDate.getMonth() + 1)
                                                && modelData.solarDay === root.nowDate.getDate()
                                            readonly property bool isSelected: modelData.solarYear === root.selYear
                                                && modelData.solarMonth === root.selMonth
                                                && modelData.solarDay === root.selDay

                                            color: isToday
                                                ? Theme.primary
                                                : (isSelected
                                                    ? Theme.withAlpha(Theme.primary, 0.20)
                                                    : (cellMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.08) : "transparent"))
                                            border.width: (isSelected && !isToday) ? 1 : 0
                                            border.color: Theme.withAlpha(Theme.primary, 0.65)
                                            opacity: modelData.inMonth ? 1.0 : 0.34

                                            Column {
                                                anchors.centerIn: parent
                                                spacing: 0

                                                StyledText {
                                                    anchors.horizontalCenter: parent.horizontalCenter
                                                    text: String(modelData.solarDay)
                                                    color: isToday
                                                        ? Theme.primaryText
                                                        : (modelData.isWeekend ? Theme.withAlpha(Theme.surfaceText, 0.84) : Theme.surfaceText)
                                                    font.pixelSize: 12
                                                    font.weight: (isToday || isSelected) ? Font.Bold : Font.Medium
                                                }

                                                StyledText {
                                                    anchors.horizontalCenter: parent.horizontalCenter
                                                    text: modelData.cellLabel
                                                    color: isToday
                                                        ? Theme.withAlpha(Theme.primaryText, 0.90)
                                                        : (modelData.isHighlight
                                                            ? "#e8826f"
                                                            : (modelData.lunarDay === 1 ? Theme.primary : Theme.surfaceVariantText))
                                                    font.pixelSize: 9
                                                    font.weight: modelData.isHighlight ? Font.DemiBold : Font.Normal
                                                }
                                            }

                                            MouseArea {
                                                id: cellMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.calSelect(modelData.solarYear, modelData.solarMonth, modelData.solarDay)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ==================== TAB 3: 开关 ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 3
                        spacing: 6

                        StyledText {
                            text: "自由控制顶栏显示模块与通知上岛，切换即时生效"
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                        }

                        Repeater {
                            model: [
                                { key: "showClock", title: "时间与日期", desc: "显示时钟与日期", def: true },
                                { key: "showTicker", title: "极简 WS 盯盘", desc: "常驻显示自选交易对实时 WebSocket 价格", def: true },
                                { key: "showMusic", title: "播放时显示音乐", desc: "仅播放时出现在岛最左侧，暂停自动收起", def: true },
                                { key: "showLyrics", title: "实时台词", desc: "播放时优先展示同步歌词（超长平滑滚动）", def: true },
                                { key: "showVisualizer", title: "声波指示", desc: "播放时显示三柱微动声波", def: true },
                                { key: "islandNotifications", title: "通知上岛（代替右上角弹窗）", desc: "所有系统/聊天/行情通知改为灵动岛下延卡片，仍保留历史", def: true },
                                { key: "islandSound", title: "通知提示音（息屏静音）", desc: "亮屏来消息播放提示音，锁屏或息屏自动完全静音", def: true },
                                { key: "kairosAlertNotify", title: "行情异动抢占", desc: "检测到市场异动时临时弹出卡片提醒 12 秒", def: true }
                            ]

                            Rectangle {
                                id: toggleRow
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 44
                                radius: 10
                                color: Theme.withAlpha(Theme.surfaceText, 0.05)
                                border.width: 1
                                border.color: Theme.withAlpha(Theme.surfaceText, 0.07)

                                readonly property bool isOn: root.settingBool(modelData.key, modelData.def)

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 12
                                    spacing: 10

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1
                                        StyledText {
                                            text: toggleRow.modelData.title
                                            color: Theme.surfaceText
                                            font.pixelSize: 12
                                            font.weight: Font.DemiBold
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: toggleRow.modelData.desc
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 10
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Rectangle {
                                        Layout.preferredWidth: 40
                                        Layout.preferredHeight: 22
                                        radius: 11
                                        color: toggleRow.isOn ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.18)

                                        Behavior on color { ColorAnimation { duration: 150 } }

                                        Rectangle {
                                            width: 18
                                            height: 18
                                            radius: 9
                                            y: 2
                                            x: toggleRow.isOn ? 20 : 2
                                            color: "#ffffff"
                                            Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.toggleSetting(toggleRow.modelData.key, toggleRow.modelData.def)
                                        }
                                    }
                                }
                            }
                        }

                        Item { Layout.fillHeight: true }
                    }
                }
            }
        }
    }
}
