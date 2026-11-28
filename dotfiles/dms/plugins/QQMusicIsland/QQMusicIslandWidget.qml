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

    // ==================== PERSISTED MODULE TOGGLES ====================
    function settingBool(key, fallback) {
        if (pluginData && pluginData[key] !== undefined) {
            return Boolean(pluginData[key])
        }
        return fallback
    }

    function toggleSetting(key, fallback) {
        const next = !settingBool(key, fallback)
        if (typeof SettingsData !== "undefined" && SettingsData.setPluginSetting) {
            SettingsData.setPluginSetting(root.pluginId || "qqMusicIsland", key, next)
        }
    }

    function setSettingExplicit(key, val) {
        if (typeof SettingsData !== "undefined" && SettingsData.setPluginSetting) {
            SettingsData.setPluginSetting(root.pluginId || "qqMusicIsland", key, Boolean(val))
        }
    }

    readonly property bool showClock: settingBool("showClock", true)
    readonly property bool showMusic: settingBool("showMusic", true)
    readonly property bool showLyrics: settingBool("showLyrics", true)
    readonly property bool showVisualizer: settingBool("showVisualizer", true)
    readonly property bool showKairos: settingBool("showKairos", true)
    readonly property bool kairosAlertNotify: settingBool("kairosAlertNotify", true)

    // ==================== SIMULATION OVERRIDE STATE (E2E ONLY, OFF BY DEFAULT) ====================
    property bool simActive: false
    property string simLyric: ""
    property string simTrackTitle: ""
    property string simTrackArtist: ""
    property string simKairosState: ""
    property real simKairosRet60: 0
    property real simKairosRet300: 0
    property real simKairosUpBreadth: 0.5
    property real simKairosDownBreadth: 0.5
    property var simKairosEvents: []
    property var simKairosNotices: []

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
        if (y < 1900) { y = 1900; m = 1 }
        if (y > 2100) { y = 2100; m = 12 }
        calYear = y
        calMonth = m
    }

    function calMoveYear(delta) {
        const y = Math.max(1900, Math.min(2100, calYear + delta))
        calYear = y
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
        calYear = y
        calMonth = m
        selYear = y
        selMonth = m
        selDay = d
    }

    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: {
            const d = new Date()
            root.nowDate = d
        }
    }

    // ==================== MUSIC & LIVE SYNCED LYRICS STATE ====================
    property int mainTab: 0         // 0=音乐, 1=Kairos, 2=万年历, 3=开关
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

    // Synced lyrics
    property var lyricLines: []
    property int currentLyricIdx: -1
    property string loadedLyricMid: ""
    property string lastMprisLyricKey: ""

    readonly property var mpris: MprisController.activePlayer
    readonly property bool isPlaying: simActive ? true : (qqmPlaying || (mpris !== null && mpris.isPlaying))
    readonly property bool hasTrack: simActive || currentQqmTrack !== null || (mpris !== null && (mpris.trackTitle || "").length > 0)

    readonly property string trackTitle: {
        if (simActive && simTrackTitle.length > 0) return simTrackTitle
        if (currentQqmTrack && currentQqmTrack.name) return currentQqmTrack.name
        if (mpris && mpris.trackTitle) return mpris.trackTitle
        return ""
    }
    readonly property string trackArtist: {
        if (simActive && simTrackArtist.length > 0) return simTrackArtist
        if (currentQqmTrack) return currentQqmTrack.singers || currentQqmTrack.singer || ""
        if (mpris && mpris.trackArtist) return mpris.trackArtist
        return ""
    }
    readonly property string trackArt: {
        if (currentQqmTrack) return currentQqmTrack.cover || currentQqmTrack.cover_url || ""
        if (mpris && mpris.trackArtUrl) return mpris.trackArtUrl
        return ""
    }
    readonly property real trackProgress: {
        if (simActive) return 0.44
        if (currentQqmTrack && qqmDurMs > 0) return Math.min(1, Math.max(0, qqmPosMs / qqmDurMs))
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
        if (simActive || currentQqmTrack || !mpris || !trackTitle) return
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
        running: !root.simActive && root.showMusic && root.showLyrics && !root.currentQqmTrack && root.mpris !== null && root.mpris.isPlaying && root.lyricLines.length > 0
        onTriggered: {
            if (root.mpris && root.mpris.position !== undefined) {
                root.updateCurrentLyric(Number(root.mpris.position) * 1000)
            }
        }
    }

    // Smooth 3-bar subtle waveform (0% CPU when paused or disabled)
    property real wavePhase: 0
    Timer {
        interval: 100
        repeat: true
        running: root.isPlaying && root.showMusic && root.showVisualizer
        onTriggered: root.wavePhase = (root.wavePhase + 0.38) % 628.0
    }

    // Poll qqm daemon status
    Timer {
        interval: root.qqmPlaying ? 600 : 2500
        repeat: true
        running: !root.simActive && root.showMusic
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

    // ==================== KAIROS REALTIME MARKET PULSE (ZERO EMOJI) ====================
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
    property bool kairosAlertFlash: false
    property bool kairosInitialized: false

    readonly property string effKairosState: (simActive && simKairosState.length > 0) ? simKairosState : kairosState
    readonly property real effKairosRet60: (simActive && simKairosState.length > 0) ? simKairosRet60 : kairosRet60
    readonly property real effKairosRet300: (simActive && simKairosState.length > 0) ? simKairosRet300 : kairosRet300
    readonly property real effKairosUpBreadth: (simActive && simKairosState.length > 0) ? simKairosUpBreadth : kairosUpBreadth
    readonly property real effKairosDownBreadth: (simActive && simKairosState.length > 0) ? simKairosDownBreadth : kairosDownBreadth
    readonly property var effKairosEvents: (simActive && simKairosEvents.length > 0) ? simKairosEvents : kairosEvents
    readonly property var effKairosNotices: (simActive && simKairosNotices.length > 0) ? simKairosNotices : kairosNotices

    readonly property bool kairosIsImpulse: effKairosState === "IMPULSE_UP" || effKairosState === "IMPULSE_DOWN"

    // Clean institutional formatting — strictly ZERO emoji
    readonly property string kairosPillText: {
        if (effKairosState === "OFFLINE") return "离线"
        const sign = effKairosRet60 >= 0 ? "+" : ""
        return sign + effKairosRet60.toFixed(2) + "%"
    }

    readonly property string kairosStateCn: {
        if (effKairosState === "IMPULSE_UP") return "上冲异动"
        if (effKairosState === "IMPULSE_DOWN") return "下杀异动"
        if (effKairosState === "DECAY") return "异动回落"
        if (effKairosState === "QUIET") return "行情平稳"
        return "未连接"
    }

    readonly property color kairosDotColor: {
        if (effKairosState === "IMPULSE_UP") return "#30d158"
        if (effKairosState === "IMPULSE_DOWN") return "#ff453a"
        if (effKairosState === "DECAY") return "#f5a524"
        if (effKairosState === "QUIET") return effKairosRet60 > 0.005 ? "#30d158" : (effKairosRet60 < -0.005 ? "#ff453a" : Theme.surfaceVariantText)
        return Theme.surfaceVariantText
    }

    readonly property color kairosValueColor: {
        if (effKairosState === "IMPULSE_UP") return "#30d158"
        if (effKairosState === "IMPULSE_DOWN") return "#ff453a"
        if (effKairosState === "DECAY") return "#f5a524"
        if (effKairosState === "QUIET") return effKairosRet60 > 0.005 ? "#30d158" : (effKairosRet60 < -0.005 ? "#ff453a" : Theme.widgetTextColor)
        return Theme.surfaceVariantText
    }

    Timer {
        id: flashResetTimer
        interval: 10000
        repeat: false
        onTriggered: root.kairosAlertFlash = false
    }

    function sendDesktopAlert(title, body, urgency) {
        if (!kairosAlertNotify) return
        Quickshell.execDetached(["notify-send", "-a", "行情", "-u", urgency || "normal", title, body])
    }

    function focusKairosApp() {
        Quickshell.execDetached([
            "sh", "-c",
            "ID=$(niri msg -j windows 2>/dev/null | node -e 'const s=require(\"fs\").readFileSync(0,\"utf8\");try{const w=JSON.parse(s).find(x=>/kairos/i.test((x.app_id||\"\")+\" \"+(x.title||\"\")));if(w)console.log(w.id)}catch{}'); if [ -n \"$ID\" ]; then niri msg action focus-window --id \"$ID\"; else notify-send -a 行情 '行情客户端未运行' '请先启动行情客户端'; fi"
        ])
    }

    Timer {
        interval: 8000
        repeat: true
        running: !root.simActive && (root.showKairos || root.kairosAlertNotify)
        triggeredOnStart: true
        onTriggered: {
            if (!kairosProc.running) kairosProc.running = true
        }
    }

    // ==================== HELPER ACTIONS ====================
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

    Component.onCompleted: Qt.callLater(refreshAccount)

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
        function search(q: string) {
            root.doSearch(q)
        }
        function calJump(ymd: string) {
            const p = String(ymd).split("-")
            if (p.length === 3) {
                root.calSelect(parseInt(p[0]), parseInt(p[1]), parseInt(p[2]))
            }
        }
        function calReset() {
            root.calResetToday()
        }
        function setToggle(key: string, val: string) {
            root.setSettingExplicit(key, val === "1" || val === "true")
        }
        function simState(lyric: string, kState: string, ret60: string, ret300: string, upB: string, notifyFlag: string) {
            root.simActive = true
            root.simTrackTitle = "稻香"
            root.simTrackArtist = "周杰伦"
            root.simLyric = lyric
            root.simKairosState = kState
            root.simKairosRet60 = parseFloat(ret60) || 0
            root.simKairosRet300 = parseFloat(ret300) || 0
            const ub = parseFloat(upB)
            root.simKairosUpBreadth = isNaN(ub) ? 0.5 : ub
            root.simKairosDownBreadth = Math.max(0, 1 - root.simKairosUpBreadth)
            if (kState === "IMPULSE_UP") {
                root.kairosAlertFlash = true
                flashResetTimer.restart()
                root.simKairosEvents = [
                    { ts: "23:44", direction: "UP", ret60: root.simKairosRet60, z60: 3.12, btc: 0.64, eth: 0.91, leaders: ["SOLUSDT", "SUIUSDT", "DOGEUSDT"] },
                    { ts: "23:18", direction: "DOWN", ret60: -0.58, z60: -2.41, btc: -0.42, eth: -0.55, leaders: ["XRPUSDT", "LINKUSDT"] }
                ]
                root.simKairosNotices = [
                    { id: "sim-1", ts: "23:44", symbol: "SOLUSDT", summary: "5m 放量突破前高，资金净流入加速", pct: 2.34 },
                    { id: "sim-2", ts: "23:39", symbol: "BTCUSDT", summary: "主动买盘占比升至 68%，基差走阔", pct: 0.64 }
                ]
                if (notifyFlag === "1") {
                    root.sendDesktopAlert("行情上冲异动 +" + root.simKairosRet60.toFixed(2) + "%", "领涨 SOLUSDT / SUIUSDT · BTC +0.64%", "critical")
                }
            } else if (kState === "IMPULSE_DOWN") {
                root.kairosAlertFlash = true
                flashResetTimer.restart()
                root.simKairosEvents = [
                    { ts: "23:45", direction: "DOWN", ret60: root.simKairosRet60, z60: -3.45, btc: -0.82, eth: -1.14, leaders: ["ETHUSDT", "SOLUSDT", "PEPEUSDT"] },
                    { ts: "23:44", direction: "UP", ret60: 0.86, z60: 3.12, btc: 0.64, eth: 0.91, leaders: ["SOLUSDT", "SUIUSDT"] }
                ]
                root.simKairosNotices = [
                    { id: "sim-3", ts: "23:45", symbol: "ETHUSDT", summary: "1m 快速跌破日内均线，空头广度 84%", pct: -1.14 },
                    { id: "sim-1", ts: "23:44", symbol: "SOLUSDT", summary: "5m 放量突破前高，资金净流入加速", pct: 2.34 }
                ]
                if (notifyFlag === "1") {
                    root.sendDesktopAlert("行情下杀异动 " + root.simKairosRet60.toFixed(2) + "%", "领跌 ETHUSDT / SOLUSDT · BTC -0.82%", "critical")
                }
            } else if (kState === "DECAY") {
                root.kairosAlertFlash = false
            } else {
                root.kairosAlertFlash = false
            }
        }
        function clearSim() {
            root.simActive = false
            root.simLyric = ""
            root.simTrackTitle = ""
            root.simTrackArtist = ""
            root.simKairosState = ""
            root.simKairosEvents = []
            root.simKairosNotices = []
            root.kairosAlertFlash = false
            if (!kairosProc.running) kairosProc.running = true
        }
    }

    // ==================== BACKEND PROCESSES ====================
    Process {
        id: statusProc
        command: ["qqm", "ctl", "status", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const st = JSON.parse(text)
                    root.qqmPlaying = (st.status === "playing")
                    root.qqmPosMs = st.position_ms || 0
                    root.qqmDurMs = st.duration_ms || 0
                    if (st.track && st.track.mid) {
                        if (!root.currentQqmTrack || root.currentQqmTrack.mid !== st.track.mid) {
                            root.currentQqmTrack = st.track
                            root.loadLyricsForMid(st.track.mid)
                        }
                        root.updateCurrentLyric(root.qqmPosMs)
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
        id: kairosProc
        command: [
            "node", "-e",
            "const fs=require('fs'),os=require('os'),p=require('path');" +
            "const dir=p.join(os.homedir(),'.local/share/kairos');" +
            "function tailJsonl(file,n){try{const lines=fs.readFileSync(p.join(dir,file),'utf8').trim().split('\\n').filter(Boolean);return lines.slice(-n).map(l=>{try{return JSON.parse(l)}catch{return null}}).filter(Boolean)}catch{return []}}" +
            "function hhmm(iso){if(!iso)return '';const d=new Date(iso);if(isNaN(d))return '';return String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0')}" +
            "const snaps=tailJsonl('market-pulse-snapshots.jsonl',1);" +
            "const snap=snaps[0]||null;" +
            "const evs=tailJsonl('market-pulse-events.jsonl',8).reverse().map(e=>({ts:hhmm(e.recorded_at),rawTs:e.recorded_at||'',direction:e.direction||'',ret60:Number(e.median_return_60s||0),z60:Number(e.median_z_60s||0),btc:Number(e.payload&&e.payload.btc_return_pct||0),eth:Number(e.payload&&e.payload.eth_return_pct||0),leaders:(e.payload&&(e.direction==='DOWN'?e.payload.laggards:e.payload.leaders)||[]).slice(0,3).map(x=>x.symbol)}));" +
            "const notices=tailJsonl('notice-journal.jsonl',8).reverse().map(n=>({id:String(n.id||n.at||''),ts:hhmm(n.at),symbol:(n.payload&&n.payload.symbol)||'',summary:(n.payload&&n.payload.trigger_facts&&n.payload.trigger_facts.fact_summary)||'',pct:Number(n.payload&&n.payload.trigger_facts&&n.payload.trigger_facts.price_change_pct||0)}));" +
            "const stale=snap&&snap.recorded_at?(Date.now()-new Date(snap.recorded_at).getTime()>180000):true;" +
            "console.log(JSON.stringify({state:(!snap||stale)?'OFFLINE':(snap.state||'QUIET'),ret60:snap?Number(snap.median_return_60s||0):0,ret300:snap?Number(snap.median_return_300s||0):0,z60:snap?Number(snap.median_z_60s||0):0,upBreadth:snap?Number(snap.up_breadth_60s||0):0,downBreadth:snap?Number(snap.down_breadth_60s||0):0,symbols:snap?Number(snap.valid_symbols||0):0,updatedAt:snap?hhmm(snap.recorded_at):'',events:evs,notices:notices}));"
        ]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text)
                    root.kairosState = d.state || "OFFLINE"
                    root.kairosRet60 = Number(d.ret60 || 0)
                    root.kairosRet300 = Number(d.ret300 || 0)
                    root.kairosZ60 = Number(d.z60 || 0)
                    root.kairosUpBreadth = Number(d.upBreadth || 0)
                    root.kairosDownBreadth = Number(d.downBreadth || 0)
                    root.kairosSymbols = Number(d.symbols || 0)
                    root.kairosUpdatedAt = d.updatedAt || ""
                    root.kairosEvents = Array.isArray(d.events) ? d.events : []
                    root.kairosNotices = Array.isArray(d.notices) ? d.notices : []

                    const newestEv = root.kairosEvents.length > 0 ? root.kairosEvents[0] : null
                    const newestNotice = root.kairosNotices.length > 0 ? root.kairosNotices[0] : null

                    if (root.kairosInitialized) {
                        if (newestEv && newestEv.rawTs && newestEv.rawTs !== root.lastEventTs) {
                            root.kairosAlertFlash = true
                            flashResetTimer.restart()
                            const dirCn = newestEv.direction === "DOWN" ? "下杀异动" : "上冲异动"
                            const sign = newestEv.ret60 >= 0 ? "+" : ""
                            const lead = newestEv.leaders && newestEv.leaders.length > 0 ? (" · " + newestEv.leaders.join(" / ")) : ""
                            root.sendDesktopAlert(
                                "行情" + dirCn + " " + sign + newestEv.ret60.toFixed(2) + "%",
                                "BTC " + (newestEv.btc >= 0 ? "+" : "") + newestEv.btc.toFixed(2) + "% · ETH " + (newestEv.eth >= 0 ? "+" : "") + newestEv.eth.toFixed(2) + "%" + lead,
                                "critical"
                            )
                        }
                        if (newestNotice && newestNotice.id && newestNotice.id !== root.lastNoticeId) {
                            root.kairosAlertFlash = true
                            flashResetTimer.restart()
                            root.sendDesktopAlert(
                                "行情提醒 · " + newestNotice.symbol,
                                newestNotice.summary || "触发异动条件",
                                "normal"
                            )
                        }
                    }

                    if (newestEv && newestEv.rawTs) root.lastEventTs = newestEv.rawTs
                    if (newestNotice && newestNotice.id) root.lastNoticeId = newestNotice.id
                    root.kairosInitialized = true
                } catch (_) {
                    root.kairosState = "OFFLINE"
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

    // ==================== UNIFIED FIXED-WIDTH HORIZONTAL BAR PILL ====================
    // Every enabled slot uses a strictly fixed width so live lyrics and Kairos ticks
    // produce ZERO horizontal jitter or layout shift.
    horizontalBarPill: Component {
        Item {
            id: pillFrame
            readonly property int clockSlotW: root.showClock ? 110 : 0
            readonly property int musicSlotW: root.showMusic ? (root.showVisualizer ? 240 : 218) : 0
            readonly property int kairosSlotW: root.showKairos ? 64 : 0
            readonly property int sep1W: (root.showClock && (root.showMusic || root.showKairos)) ? 15 : 0
            readonly property int sep2W: (root.showMusic && root.showKairos) ? 15 : 0

            implicitWidth: Math.max(64, clockSlotW + sep1W + musicSlotW + sep2W + kairosSlotW + 12)
            implicitHeight: Math.max(22, root.widgetThickness - 6)
            clip: true

            Behavior on implicitWidth {
                NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
            }

            Row {
                anchors.centerIn: parent
                spacing: 0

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

                // Hairline Separator 1
                Item {
                    visible: root.showClock && (root.showMusic || root.showKairos)
                    width: visible ? 15 : 0
                    height: 22
                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: 11
                        color: Theme.withAlpha(Theme.surfaceText, 0.18)
                    }
                }

                // 2. Music + Fixed-Width Live Lyrics Slot (Fixed 240px / 218px)
                Item {
                    visible: root.showMusic
                    width: visible ? (root.showVisualizer ? 240 : 218) : 0
                    height: 22

                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        spacing: 7

                        // Minimal 20x20 rounded cover (pure geometric bars when idle — zero emoji)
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

                        // Fixed 190px viewport with smooth auto-marquee for long lyrics
                        Item {
                            id: lyricViewport
                            width: 190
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
                                color: (root.isPlaying && root.showLyrics && root.currentLyricText.length > 0) ? Theme.primary : Theme.widgetTextColor
                                font.pixelSize: 12
                                font.weight: root.hasTrack ? Font.DemiBold : Font.Normal
                                maximumLineCount: 1

                                SequentialAnimation on x {
                                    id: marqueeAnim
                                    running: lyricViewport.overflowPx > 4 && root.showMusic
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
                                    marqueeAnim.restart()
                                    if (lyricViewport.overflowPx <= 4) x = 0
                                }
                            }
                        }

                        // Fixed 14px minimalist 3-bar audio indicator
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
                                        color: root.isPlaying ? Theme.primary : Theme.withAlpha(Theme.surfaceVariantText, 0.45)
                                        height: root.isPlaying
                                            ? (4 + 8 * (0.5 + 0.5 * Math.sin(root.wavePhase * (1.0 + index * 0.35) + index * 1.9)))
                                            : (index === 1 ? 6 : 3.5)
                                    }
                                }
                            }
                        }
                    }
                }

                // Hairline Separator 2
                Item {
                    visible: root.showMusic && root.showKairos
                    width: visible ? 15 : 0
                    height: 22
                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: 11
                        color: Theme.withAlpha(Theme.surfaceText, 0.18)
                    }
                }

                // 3. Market Pulse (Fixed 64px, zero dot, zero emoji)
                Item {
                    visible: root.showKairos
                    width: visible ? 64 : 0
                    height: 22

                    Rectangle {
                        anchors.fill: parent
                        anchors.topMargin: 1
                        anchors.bottomMargin: 1
                        radius: 10
                        color: (root.kairosIsImpulse || root.kairosAlertFlash)
                            ? Theme.withAlpha(root.kairosDotColor, 0.18)
                            : Theme.withAlpha(Theme.surfaceText, 0.06)
                        border.width: 1
                        border.color: (root.kairosIsImpulse || root.kairosAlertFlash)
                            ? Theme.withAlpha(root.kairosDotColor, 0.48)
                            : Theme.withAlpha(Theme.surfaceText, 0.09)

                        StyledText {
                            anchors.centerIn: parent
                            text: root.kairosPillText
                            color: root.kairosValueColor
                            font.pixelSize: 11
                            font.weight: (root.kairosIsImpulse || root.kairosAlertFlash) ? Font.Bold : Font.DemiBold
                        }
                    }
                }
            }
        }
    }

    // ==================== EXPANDED POPOUT (KISS · 424x486) ====================
    popoutWidth: 424
    popoutHeight: 486

    popoutContent: Component {
        PopoutComponent {
            id: popoutContainer
            headerText: ""
            showCloseButton: false

            Item {
                width: parent.width
                height: 468

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 10

                    // ---- Top Segmented Control (4 clean Chinese labels, zero icons/emojis) ----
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
                                            if (modelData.idx === 1 && !root.simActive && !kairosProc.running) kairosProc.running = true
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

                        // Compact Now Playing Card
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
                                                : (root.trackArtist.length > 0 ? root.trackArtist : "搜索歌名或切到「我喜欢」播放")
                                            color: root.currentLyricText.length > 0 ? Theme.primary : Theme.surfaceVariantText
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }
                                    }

                                    // Clean geometric transport controls (Prev / Play-Pause / Next)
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

                                // Subtle progress hairline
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

                        // Search Bar (KISS)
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

                        // Track List (Search / Liked)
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

                        // Full Synced Lyrics View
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

                    // ==================== TAB 1: KAIROS (ZERO EMOJI, INSTITUTIONAL) ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 1
                        spacing: 10

                        // Status Header
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 48
                            radius: 12
                            color: root.kairosIsImpulse
                                ? Theme.withAlpha(root.kairosDotColor, 0.14)
                                : Theme.withAlpha(Theme.surfaceText, 0.05)
                            border.width: 1
                            border.color: root.kairosIsImpulse
                                ? Theme.withAlpha(root.kairosDotColor, 0.42)
                                : Theme.withAlpha(Theme.surfaceText, 0.08)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 10
                                spacing: 8

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    StyledText {
                                        text: root.kairosStateCn
                                        color: root.kairosIsImpulse ? root.kairosDotColor : Theme.surfaceText
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                    }
                                    StyledText {
                                        text: (root.kairosSymbols > 0 ? (root.kairosSymbols + " 标的") : "实时脉冲监控") + (root.kairosUpdatedAt ? (" · 更新 " + root.kairosUpdatedAt) : "")
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 10
                                    }
                                }

                                Rectangle {
                                    Layout.preferredWidth: 56
                                    Layout.preferredHeight: 26
                                    radius: 7
                                    color: Theme.withAlpha(Theme.surfaceText, 0.09)
                                    StyledText {
                                        anchors.centerIn: parent
                                        text: "打开"
                                        color: Theme.surfaceText
                                        font.pixelSize: 11
                                        font.weight: Font.DemiBold
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.focusKairosApp()
                                    }
                                }
                            }
                        }

                        // 3 Minimal Bento Metric Cards
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            // 60s Median
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 62
                                radius: 10
                                color: Theme.withAlpha(Theme.surfaceText, 0.05)
                                border.width: 1
                                border.color: Theme.withAlpha(Theme.surfaceText, 0.07)

                                ColumnLayout {
                                    anchors.centerIn: parent
                                    spacing: 3
                                    StyledText {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: "60s 中位"
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 10
                                    }
                                    StyledText {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: (root.effKairosRet60 >= 0 ? "+" : "") + root.effKairosRet60.toFixed(2) + "%"
                                        color: root.effKairosRet60 > 0.005 ? "#30d158" : (root.effKairosRet60 < -0.005 ? "#ff453a" : Theme.surfaceText)
                                        font.pixelSize: 15
                                        font.weight: Font.Bold
                                    }
                                }
                            }

                            // 5m Median
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 62
                                radius: 10
                                color: Theme.withAlpha(Theme.surfaceText, 0.05)
                                border.width: 1
                                border.color: Theme.withAlpha(Theme.surfaceText, 0.07)

                                ColumnLayout {
                                    anchors.centerIn: parent
                                    spacing: 3
                                    StyledText {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: "5m 中位"
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 10
                                    }
                                    StyledText {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: (root.effKairosRet300 >= 0 ? "+" : "") + root.effKairosRet300.toFixed(2) + "%"
                                        color: root.effKairosRet300 > 0.005 ? "#30d158" : (root.effKairosRet300 < -0.005 ? "#ff453a" : Theme.surfaceText)
                                        font.pixelSize: 15
                                        font.weight: Font.Bold
                                    }
                                }
                            }

                            // Breadth with intuitive visual split bar
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 62
                                radius: 10
                                color: Theme.withAlpha(Theme.surfaceText, 0.05)
                                border.width: 1
                                border.color: Theme.withAlpha(Theme.surfaceText, 0.07)

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 9
                                    spacing: 5

                                    StyledText {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: "多空广度"
                                        color: Theme.surfaceVariantText
                                        font.pixelSize: 10
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        StyledText {
                                            text: Math.round(root.effKairosUpBreadth * 100) + "%"
                                            color: "#30d158"
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                        }
                                        Item { Layout.fillWidth: true }
                                        StyledText {
                                            text: Math.round(root.effKairosDownBreadth * 100) + "%"
                                            color: "#ff453a"
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                        }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 4
                                        radius: 2
                                        color: Theme.withAlpha("#ff453a", 0.55)
                                        Rectangle {
                                            width: parent.width * Math.min(1, Math.max(0, root.effKairosUpBreadth))
                                            height: parent.height
                                            radius: 2
                                            color: "#30d158"
                                        }
                                    }
                                }
                            }
                        }

                        // Events Section
                        StyledText {
                            text: "近期异动"
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 110

                            ListView {
                                id: evList
                                anchors.fill: parent
                                clip: true
                                spacing: 5
                                model: root.effKairosEvents.slice(0, 4)

                                delegate: Rectangle {
                                    required property var modelData
                                    width: evList.width
                                    height: 48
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
                                            Layout.preferredWidth: 38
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
                                visible: root.effKairosEvents.length === 0
                                text: "暂无市场异动"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }
                        }

                        // Notices Section
                        StyledText {
                            text: "标的提醒"
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            ListView {
                                id: noticeList
                                anchors.fill: parent
                                clip: true
                                spacing: 5
                                model: root.effKairosNotices.slice(0, 4)

                                delegate: Rectangle {
                                    required property var modelData
                                    width: noticeList.width
                                    height: 44
                                    radius: 9
                                    color: Theme.withAlpha(Theme.surfaceText, 0.04)

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10
                                        anchors.rightMargin: 10
                                        spacing: 8

                                        StyledText {
                                            text: modelData.ts || ""
                                            color: Theme.surfaceVariantText
                                            font.pixelSize: 10
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: modelData.symbol || ""
                                                color: Theme.surfaceText
                                                font.pixelSize: 11
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: modelData.summary || ""
                                                color: Theme.surfaceVariantText
                                                font.pixelSize: 10
                                                elide: Text.ElideRight
                                            }
                                        }

                                        StyledText {
                                            visible: modelData.pct !== 0
                                            text: (modelData.pct >= 0 ? "+" : "") + Number(modelData.pct || 0).toFixed(2) + "%"
                                            color: modelData.pct >= 0 ? "#30d158" : "#ff453a"
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.effKairosNotices.length === 0
                                text: "暂无标的提醒"
                                color: Theme.surfaceVariantText
                                font.pixelSize: 11
                            }
                        }
                    }

                    // ==================== TAB 2: 万年历（阳历 + 农历 + 节气 + 干支生肖） ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 2
                        spacing: 10

                        // Selected Day Neo-Traditional Minimalist Card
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

                                // Large Gregorian Day Number
                                StyledText {
                                    text: root.pad2(root.selDay)
                                    color: Theme.surfaceText
                                    font.pixelSize: 40
                                    font.weight: Font.Light
                                }

                                // Vertical Hairline
                                Rectangle {
                                    Layout.preferredWidth: 1
                                    Layout.preferredHeight: 46
                                    color: Theme.withAlpha(Theme.surfaceText, 0.14)
                                }

                                // Lunar + GanZhi + Solar Term Details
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

                        // Perpetual Calendar Month/Year Controls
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

                        // Perpetual Calendar Grid (Solar + Lunar / Solar Term / Festival)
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

                    // ==================== TAB 3: 开关 (KISS) ====================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.mainTab === 3
                        spacing: 7

                        StyledText {
                            text: "自由控制顶栏显示模块与提醒，关闭后即时隐藏"
                            color: Theme.surfaceVariantText
                            font.pixelSize: 11
                        }

                        Repeater {
                            model: [
                                { key: "showClock", title: "时间与日期", desc: "顶栏左侧固定槽位显示时钟与日期", def: true },
                                { key: "showMusic", title: "音乐与播控", desc: "顶栏中间固定宽度显示封面与歌名", def: true },
                                { key: "showLyrics", title: "实时台词", desc: "播放时优先展示同步歌词（超长平滑滚动）", def: true },
                                { key: "showVisualizer", title: "声波指示", desc: "播放时显示三柱细微动态声波", def: true },
                                { key: "showKairos", title: "行情脉冲", desc: "顶栏右侧固定槽位显示 60s 市场中位数", def: true },
                                { key: "kairosAlertNotify", title: "行情异动通知", desc: "默认开启，检测到异动或提醒时弹出系统通知", def: true }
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

                                    // Clean iOS-style switch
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
