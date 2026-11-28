import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins
import "lunar.js" as Lunar

PluginComponent {
    id: root

    // ==================== PERSISTED SETTINGS (FIXED REACTIVE + DISK SYNC) ====================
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
        // 1. Optimistic local reactive update via object replacement (0ms UI feedback)
        const next = Object.assign({}, root.pluginData || {})
        next[key] = val
        root.pluginData = next
        // 2. Persist via DMS PluginService (writes plugin_settings.json + emits pluginDataChanged)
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

    onKairosAlertNotifyChanged: {
        if (!kairosAlertNotify) {
            alertQueue = []
            dismissAlert()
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

    // Single coalesced reactive config signature: triggers worker sync on ANY source of change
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

    function formatPrice(val) {
        const n = Number(val)
        if (!Number.isFinite(n) || n <= 0) return "--"
        if (n >= 1000) {
            return Math.round(n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",")
        }
        if (n >= 100) return n.toFixed(1)
        if (n >= 1) return n.toFixed(2)
        if (n >= 0.01) return n.toFixed(4)
        // Tiny positive prices: use 3 significant digits instead of truncating to 0.00000
        const sig = Number(n.toPrecision(3))
        if (sig >= 0.0001) return sig.toFixed(6).replace(/0+$/, "")
        return sig.toExponential(2)
    }

    function toggleWatchSymbol(raw) {
        const sym = normalizeSymbol(raw)
        if (!sym) return
        const list = tickerSymbols.slice()
        const idx = list.indexOf(sym)
        if (idx >= 0) {
            list.splice(idx, 1)
        } else {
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

    // ==================== PREEMPTIVE ALERT STATE (PRIORITY 1, BOUNDED QUEUE) ====================
    property bool alertActive: false
    property string alertKind: "neutral"   // "up" | "down" | "notice" | "neutral"
    property string alertTitle: ""
    property string alertDetail: ""
    property real alertRemainRatio: 1.0
    property int alertDurationMs: 12000
    property double alertEndMs: 0
    property var alertQueue: []

    readonly property color alertAccentColor: {
        if (alertKind === "up") return "#30d158"
        if (alertKind === "down") return "#ff453a"
        if (alertKind === "notice") return Theme.primary
        return Theme.surfaceText
    }

    function showAlertItem(item) {
        alertKind = item.kind || "neutral"
        alertTitle = String(item.title || "")
        alertDetail = String(item.detail || "")
        alertDurationMs = Math.max(4000, item.durationMs || 12000)
        alertEndMs = Date.now() + alertDurationMs
        alertRemainRatio = 1.0
        alertActive = true
        alertCountdownTimer.restart()
        if (item.sendDesktop && kairosAlertNotify) {
            const urg = (alertKind === "up" || alertKind === "down") ? "critical" : "normal"
            Quickshell.execDetached(["notify-send", "-a", "行情", "-u", urg, alertTitle, alertDetail])
        }
    }

    function triggerPreemptAlert(kind, title, detail, durationMs, sendDesktop) {
        const item = { kind: kind || "neutral", title: String(title || ""), detail: String(detail || ""), durationMs: durationMs || 12000, sendDesktop: !!sendDesktop }
        if (alertActive) {
            const q = alertQueue.slice()
            if (q.length < 3) {
                q.push(item)
                alertQueue = q
            }
            return
        }
        showAlertItem(item)
    }

    function dismissAlert() {
        alertCountdownTimer.stop()
        if (alertQueue.length > 0) {
            const q = alertQueue.slice()
            const next = q.shift()
            alertQueue = q
            showAlertItem(next)
            return
        }
        alertActive = false
        alertRemainRatio = 0
    }

    function dismissAllAlerts() {
        alertQueue = []
        alertCountdownTimer.stop()
        alertActive = false
        alertRemainRatio = 0
    }

    Timer {
        id: alertCountdownTimer
        interval: 100
        repeat: true
        running: false
        onTriggered: {
            const left = root.alertEndMs - Date.now()
            if (left <= 0) {
                root.dismissAlert()
            } else {
                root.alertRemainRatio = Math.max(0, Math.min(1, left / root.alertDurationMs))
            }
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

    // ==================== MUSIC & LIVE SYNCED LYRICS (ONLY ON BAR WHEN PLAYING!) ====================
    property int mainTab: 0         // 0=音乐, 1=行情, 2=日历, 3=开关
    property int musicSubTab: 0     // 0=搜索, 1=我喜欢, 2=台词, 3=账号
    property string searchQuery: ""
    property var searchResults: []
    property var likedTracks: []
    property var likedIds: ({})
    property bool loggedIn: false
    property string uin: ""
    property string qrPath: ""
    property string qrStatus: ""
    property bool loading: false
    property string statusMsg: ""
    property var currentQqmTrack: null
    property bool qqmPlaying: false
    property int qqmPosMs: 0
    property int qqmDurMs: 0

    property var lyricLines: []
    property int currentLyricIdx: -1
    property string loadedLyricMid: ""
    property string lastMprisLyricKey: ""

    readonly property var mpris: MprisController.activePlayer
    readonly property bool mprisPlaying: mpris !== null && mpris.isPlaying
    // Strictly select active playback source so a paused qqm track never hijacks an active MPRIS player
    readonly property bool useQqmSource: qqmPlaying || (!mprisPlaying && currentQqmTrack !== null)
    readonly property bool isPlaying: simActive ? simPlaying : (qqmPlaying || mprisPlaying)
    readonly property bool hasTrack: (simActive && simTrackTitle.length > 0)
        || (useQqmSource && currentQqmTrack !== null)
        || (mpris !== null && (mpris.trackTitle || "").length > 0)

    // Strict mutually exclusive bar priority mode: alert > music (playing only) > ticker > idle
    readonly property string barMode: {
        if (alertActive) return "alert"
        if (showMusic && isPlaying) return "music"
        if (showTicker && tickerSymbols.length > 0) return "ticker"
        return "idle"
    }
    readonly property bool musicBarVisible: barMode === "music"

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
    readonly property real trackProgress: {
        if (simActive) return 0.44
        if (useQqmSource && currentQqmTrack && qqmDurMs > 0) return Math.min(1, Math.max(0, qqmPosMs / qqmDurMs))
        if (mpris && mpris.length > 0) return Math.min(1, Math.max(0, mpris.position / mpris.length))
        return 0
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
        if (simActive || useQqmSource || !mpris || !trackTitle) return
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

    // Smooth 3-bar waveform (0% CPU when hidden, preempted, or surface is not live)
    property real wavePhase: 0
    Timer {
        interval: 100
        repeat: true
        running: root.surfaceLive && root.musicBarVisible && root.showVisualizer
        onTriggered: root.wavePhase = (root.wavePhase + 0.38) % 628.0
    }

    // Adaptive qqm daemon polling (fast while playing, lazy when idle)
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

    // ==================== MINIMAL TICKER & KAIROS ANOMALY STATE ====================
    property var tickerPrices: ({})
    property string tickerSource: ""
    property string tickerUpdatedAt: ""
    property bool tickerOk: true
    property int tickerCycleIdx: 0

    // Rotate displayed ticker pair smoothly when > visible slot count (only when ticker mode is active)
    readonly property int tickerVisibleCount: {
        if (barMode !== "ticker" || tickerSymbols.length === 0) return 0
        return Math.min(2, tickerSymbols.length)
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
                price: root.tickerOk ? formatPrice(tickerPrices[sym]) : "--"
            })
        }
        return out
    }

    Timer {
        interval: 5500
        repeat: true
        running: root.surfaceLive && root.barMode === "ticker" && root.tickerSymbols.length > root.tickerVisibleCount && root.tickerVisibleCount > 0
        onTriggered: root.tickerCycleIdx = (root.tickerCycleIdx + 1) % Math.max(1, root.tickerSymbols.length)
    }

    // Kairos background anomaly monitor (NEVER permanently pinned on bar — preempts only on new anomaly!)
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

    // ==================== PERSISTENT DATA WORKER (ZERO FORK CHURN) ====================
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
            // Only reset backoff once valid data actually flows from the worker
            root.workerRestartDelayMs = 2000
            root.lastWorkerError = ""
            if (msg.type === "ticker") {
                root.tickerOk = !!msg.ok
                root.tickerSource = String(msg.source || "")
                if (msg.ok && msg.updatedAt) root.tickerUpdatedAt = String(msg.updatedAt)
                if (msg.prices && typeof msg.prices === "object") {
                    root.tickerPrices = msg.prices
                }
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
                            dirCn + " " + sign + newestEv.ret60.toFixed(2) + "%" + lead,
                            "BTC " + (newestEv.btc >= 0 ? "+" : "") + newestEv.btc.toFixed(2) + "% · ETH " + (newestEv.eth >= 0 ? "+" : "") + newestEv.eth.toFixed(2) + "%",
                            12000,
                            true
                        )
                    }
                    // Independent check: simultaneous notice is enqueued instead of silently marked read
                    if (newestNotice && newestNotice.id && newestNotice.id !== root.lastNoticeId) {
                        const sign = newestNotice.pct >= 0 ? "+" : ""
                        const pctStr = newestNotice.pct !== 0 ? (" " + sign + newestNotice.pct.toFixed(2) + "%") : ""
                        root.triggerPreemptAlert(
                            newestNotice.pct < 0 ? "down" : (newestNotice.pct > 0 ? "up" : "notice"),
                            shortSym(newestNotice.symbol) + pctStr + (newestNotice.summary ? (" · " + newestNotice.summary) : ""),
                            newestNotice.summary || "触发异动条件",
                            12000,
                            true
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
                if (line && line.trim().length > 0) {
                    root.lastWorkerError = String(line).slice(0, 160)
                }
            }
        }
        onStarted: Qt.callLater(root.pushWorkerConfig)
        onRunningChanged: {
            if (!running && !root._destroying) {
                root.scheduleWorkerRestart()
            }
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
        Qt.callLater(refreshAccount)
        Qt.callLater(pushWorkerConfig)
    }
    Component.onDestruction: {
        _destroying = true
        workerRestartTimer.stop()
        alertCountdownTimer.stop()
        dataWorker.running = false
    }

    onInteractionActiveChanged: {
        if (interactionActive && alertActive) {
            mainTab = 1
            dismissAllAlerts()
        }
    }

    // ==================== MUSIC HELPER ACTIONS ====================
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

    function playFromList(tracks, index) {
        if (!tracks || index < 0 || index >= tracks.length) return
        simActive = false
        currentQqmTrack = tracks[index]
        qqmPlaying = true
        statusMsg = ""
        if (currentQqmTrack.mid) loadLyricsForMid(currentQqmTrack.mid)
        const payload = JSON.stringify({ tracks: tracks, index: index })
        const b64 = Qt.btoa(unescape(encodeURIComponent(payload)))
        playProc.running = false
        playProc.command = ["sh", "-c", "printf '%s' \"$1\" | base64 -d | qqm ctl play-json", "_", b64]
        playProc.running = true
    }

    function toggleLikeTrack(track) {
        if (!track) return
        if (!loggedIn) {
            mainTab = 0
            musicSubTab = 3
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
        if (currentQqmTrack) {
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
            if (!isNaN(n) && n >= 0 && n <= 3) root.mainTab = n
        }
        function setMusicSub(idx: string) {
            const n = parseInt(idx)
            if (!isNaN(n) && n >= 0 && n <= 3) root.musicSubTab = n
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
            root.triggerPreemptAlert(kind, title, detail, 12000, notifyFlag === "1")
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
        id: mprisLyricLookupProc
        command: ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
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
                    root.uin = obj.uin ? String(obj.uin) : ""
                } catch (_) {
                    root.loggedIn = false
                    root.uin = ""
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
                    const map = {}
                    for (let i = 0; i < root.likedTracks.length; i++) {
                        map[String(root.likedTracks[i].id)] = true
                    }
                    root.likedIds = map
                    root.statusMsg = root.likedTracks.length > 0 ? "" : "我喜欢列表为空"
                } catch (_) {
                    root.likedTracks = []
                    root.statusMsg = "请先在账号页扫码登录"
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
                    } else if (ev.event === "scan") {
                        root.qrStatus = "等待扫码..."
                    } else if (ev.event === "confirm") {
                        root.qrStatus = "已扫码，请在手机确认"
                    } else if (ev.event === "success") {
                        root.qrPath = ""
                        root.qrStatus = "登录成功"
                        root.loggedIn = true
                        root.uin = String(ev.uin || "")
                        root.loadLiked()
                    } else if (ev.event === "timeout") {
                        root.qrStatus = "二维码已过期，请重新获取"
                    } else if (ev.event === "refused") {
                        root.qrStatus = "已取消登录"
                    } else if (ev.event === "error") {
                        root.qrStatus = "登录出错：" + (ev.message || "")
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
            root.uin = ""
            root.likedTracks = []
            root.likedIds = ({})
            root.statusMsg = "已退出登录"
        }
    }

    // ==================== TRUE iOS / macOS DYNAMIC ISLAND BAR PILL ====================
    // Strictly mutually exclusive dynamic slot: alert > music (playing only) > ticker > idle
    horizontalBarPill: Component {
        Item {
            id: pillFrame

            readonly property bool showAlertSlot: root.barMode === "alert"
            readonly property bool showMusicSlot: root.barMode === "music"
            readonly property bool showTickerSlot: root.barMode === "ticker"
            readonly property bool anyActive: root.showClock || showAlertSlot || showMusicSlot || showTickerSlot

            readonly property int clockSlotW: root.showClock ? 110 : 0
            readonly property int alertSlotW: showAlertSlot ? 256 : 0
            readonly property int tickerSlotW: showTickerSlot ? (root.barTickerPairs.length * 102) : 0
            readonly property int musicSlotW: showMusicSlot ? (root.showVisualizer ? 236 : 214) : 0
            readonly property int sep1W: (root.showClock && (showAlertSlot || showMusicSlot || showTickerSlot)) ? 14 : 0
            readonly property int fallbackW: anyActive ? 0 : 40

            implicitWidth: Math.max(48, clockSlotW + sep1W + alertSlotW + tickerSlotW + musicSlotW + fallbackW + 12)
            implicitHeight: Math.max(22, root.widgetThickness - 6)
            clip: true

            Behavior on implicitWidth {
                NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
            }

            Row {
                anchors.centerIn: parent
                spacing: 0

                // Fallback minimal anchor when every bar module is OFF (prevents lockout)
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

                // 1. Clock + Date (Fixed 110px)
                Item {
                    visible: root.showClock
                    width: visible ? 110 : 0
                    height: 22

                    Row {
                        anchors.centerIn: parent
                        spacing: 6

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

                // Hairline Separator
                Item {
                    visible: pillFrame.sep1W > 0
                    width: visible ? 14 : 0
                    height: 22
                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: 11
                        color: Theme.withAlpha(Theme.surfaceText, 0.18)
                    }
                }

                // PRIORITY 1: Preemptive Anomaly Alert Banner (Fixed 256px, inset countdown bar)
                Item {
                    visible: pillFrame.showAlertSlot
                    width: visible ? 256 : 0
                    height: 22

                    Rectangle {
                        anchors.fill: parent
                        anchors.topMargin: 1
                        anchors.bottomMargin: 1
                        radius: 10
                        color: Theme.withAlpha(root.alertAccentColor, 0.18)
                        border.width: 1
                        border.color: Theme.withAlpha(root.alertAccentColor, 0.52)

                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            horizontalAlignment: Text.AlignHCenter
                            text: root.alertTitle
                            color: root.alertAccentColor
                            font.pixelSize: 11
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }

                        // Inset countdown bar cleanly inside the rounded pill corners
                        Item {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            anchors.bottomMargin: 1
                            height: 2

                            Rectangle {
                                anchors.left: parent.left
                                height: 2
                                radius: 1
                                width: parent.width * root.alertRemainRatio
                                color: Theme.withAlpha(root.alertAccentColor, 0.85)
                            }
                        }
                    }
                }

                // PRIORITY 3: Minimal Price-Only Watchlist Ticker (Fixed 102px per pair, zero emoji/dots)
                Row {
                    visible: pillFrame.showTickerSlot
                    height: 22
                    spacing: 0

                    Repeater {
                        model: root.barTickerPairs

                        Item {
                            required property var modelData
                            required property int index
                            width: 102
                            height: 22
                            clip: true

                            Row {
                                anchors.centerIn: parent
                                spacing: 5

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
                                    elide: Text.ElideRight
                                    width: Math.min(implicitWidth, 62)
                                }
                            }
                        }
                    }
                }

                // PRIORITY 2: Active Music + Live Lyrics (ONLY while playing, mutually exclusive with ticker)
                Item {
                    visible: pillFrame.showMusicSlot
                    width: visible ? (root.showVisualizer ? 236 : 214) : 0
                    height: 22

                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        spacing: 7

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
                            width: 186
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
                    }
                }
            }
        }
    }

    // ==================== EXPANDED POPOUT (KISS · 424x496) ====================
    popoutWidth: 424
    popoutHeight: 496

    popoutContent: Component {
        PopoutComponent {
            id: popoutContainer
            headerText: ""
            showCloseButton: false

            Item {
                width: parent.width
                height: 478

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

                                    StyledText {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: root.mainTab === modelData.idx ? Theme.surfaceText : Theme.surfaceVariantText
                                        font.pixelSize: 12
                                        font.weight: root.mainTab === modelData.idx ? Font.DemiBold : Font.Normal
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.mainTab = modelData.idx
                                            if (modelData.idx === 1) root.pushWorkerConfig()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ==================== TAB 0: 音乐 ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 0
                        spacing: 9

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 86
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

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: root.hasTrack ? root.trackTitle : "未在播放"
                                            color: Theme.surfaceText
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: root.currentLyricText.length > 0
                                                ? root.currentLyricText
                                                : (root.trackArtist.length > 0 ? root.trackArtist : "仅播放时自动出现在顶栏")
                                            color: root.currentLyricText.length > 0 ? Theme.primary : Theme.surfaceVariantText
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }
                                    }

                                    Row {
                                        spacing: 4

                                        Rectangle {
                                            width: 28; height: 28; radius: 14
                                            color: prevMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"
                                            StyledText { anchors.centerIn: parent; text: "‹"; font.pixelSize: 18; color: Theme.surfaceText }
                                            MouseArea { id: prevMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.mediaAction("prev") }
                                        }

                                        Rectangle {
                                            width: 30; height: 30; radius: 15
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
                                            width: 28; height: 28; radius: 14
                                            color: nextMa.containsMouse ? Theme.withAlpha(Theme.surfaceText, 0.10) : "transparent"
                                            StyledText { anchors.centerIn: parent; text: "›"; font.pixelSize: 18; color: Theme.surfaceText }
                                            MouseArea { id: nextMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.mediaAction("next") }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 3
                                    radius: 1.5
                                    color: Theme.withAlpha(Theme.surfaceText, 0.10)
                                    Rectangle {
                                        width: parent.width * root.trackProgress
                                        height: parent.height
                                        radius: 1.5
                                        color: Theme.primary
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

                        // Compact Sub-tabs
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: [
                                    { label: "搜索结果", idx: 0 },
                                    { label: "我喜欢", idx: 1 },
                                    { label: "实时台词", idx: 2 },
                                    { label: root.loggedIn ? "已登录" : "登录账号", idx: 3 }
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
                                            if (modelData.idx === 1 && root.likedTracks.length === 0) root.loadLiked()
                                            if (modelData.idx === 3) root.refreshAccount()
                                        }
                                    }
                                }
                            }
                        }

                        // Track List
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

                        // Full Synced Lyrics
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 2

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

                        // Account & QR Login
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: root.musicSubTab === 3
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
                                        text: root.loggedIn ? ("已登录 · UIN " + root.uin) : "未登录 QQ 音乐"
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
                                text: root.qrStatus.length > 0 ? root.qrStatus : "登录后可同步「我喜欢」歌单并在线收藏"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }

                            Item { Layout.fillHeight: true }
                        }
                    }

                    // ==================== TAB 1: 行情（极简自选盯盘 + 异动提醒流） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 1
                        spacing: 9

                        // 1. Watchlist Picker Header & Custom Symbol Input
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
                                text: (root.tickerUpdatedAt ? ("更新 " + root.tickerUpdatedAt) : "") + (root.tickerSource ? (" · " + root.tickerSource.toUpperCase()) : "")
                                color: Theme.surfaceVariantText
                                font.pixelSize: 10
                            }
                            StyledText {
                                text: root.tickerSymbols.length + "/8"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 10
                            }
                        }

                        // Preset Quick-Toggle Chips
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

                        // Custom Symbol Input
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

                        // Live Watchlist Prices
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
                                            text: root.formatPrice(root.tickerPrices[modelData])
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

                        // Divider
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: Theme.withAlpha(Theme.surfaceText, 0.08)
                        }

                        // 2. Anomaly Feed (Preempts bar only when anomaly fires)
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
                                    text: "有新异动时临时抢占灵动岛 12 秒，平时不常驻"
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

                    // ==================== TAB 3: 开关 (INSTANT REACTIVE + PERSISTED) ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 3
                        spacing: 7

                        StyledText {
                            text: "自由控制顶栏显示模块与异动抢占，切换即时生效"
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                        }

                        Repeater {
                            model: [
                                { key: "showClock", title: "时间与日期", desc: "顶栏左侧固定槽位显示时钟与日期", def: true },
                                { key: "showTicker", title: "极简盯盘", desc: "顶栏常驻显示自选交易对实时价格（行情页自由增删）", def: true },
                                { key: "showMusic", title: "播放时显示音乐", desc: "仅在播放音乐时展开，暂停自动收起", def: true },
                                { key: "showLyrics", title: "实时台词", desc: "播放时优先展示同步歌词（超长平滑滚动）", def: true },
                                { key: "showVisualizer", title: "声波指示", desc: "播放时显示三柱微动声波", def: true },
                                { key: "kairosAlertNotify", title: "行情异动抢占与通知", desc: "检测到异动时临时抢占灵动岛 12 秒并弹出系统通知", def: true }
                            ]

                            Rectangle {
                                id: toggleRow
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 54
                                radius: 11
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
                                        spacing: 2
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
