// TokenSteve — KDE Plasma 6 panel widget.
// Design: Apple HIG hard thresholds + Tokamak material roles (see
// DESIGN.md): Frost shell, Pastel cards, Glaze interactive controls,
// receding inactive controls, critically-damped-style spring motion.
// Tokamak is an unofficial KDE design proposal, adapted here, not copied.
// Data: Rust backend /usr/bin/tokensteve --json
import QtQuick
import "."
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.plasma.extras as PlasmaExtras
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as Plasma5Support
import Qt5Compat.GraphicalEffects

PlasmoidItem {
    id: root
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Layout.fillHeight: true
    Layout.fillWidth: false

    property var report: null
    property bool loading: false
    property string errorText: ""
    readonly property string themeName: plasmoid.configuration.theme || "black"
    // Tokamak derives its tint from the system accent. A plasmoid cannot
    // read the wallpaper accent, so use KDE's highlight colour instead.
    readonly property color accent: themeName === "orange" ? "#ff7a1a"
        : themeName === "light" ? "#0071e3" : Kirigami.Theme.highlightColor
    // Legacy config key glassIntensity now controls Frost/Glaze specular.
    readonly property real materialIntensity:
        (plasmoid.configuration.glassIntensity === undefined
            ? 60 : plasmoid.configuration.glassIntensity) / 100
    // Frost: 94% opaque accent-tinted shell. Real backdrop blur depends on
    // Plasma/KWin popup handling, so opacity carries readability on its own.
    readonly property color frostColor: Qt.rgba(
        0.045 + accent.r * 0.055,
        0.055 + accent.g * 0.055,
        0.075 + accent.b * 0.055, 0.94)
    readonly property color frostBorder: Qt.rgba(
        accent.r, accent.g, accent.b, 0.10 + 0.18 * materialIntensity)
    // Glaze: interactive surfaces lit by hover / checked state.
    readonly property color glazeChecked: Qt.rgba(
        accent.r, accent.g, accent.b, 0.30)
    readonly property color glazeHover: Qt.rgba(
        accent.r, accent.g, accent.b, 0.16)
    readonly property real secondaryOpacity: 0.72
    readonly property int refreshMinutes: plasmoid.configuration.refreshMinutes || 5
    readonly property string compactMode: plasmoid.configuration.compactMode || "today"
    readonly property bool showLabel: plasmoid.configuration.showLabel !== false
    property var codexProvider: null
    property var updateInfo: null
    property bool updating: false
    property string updateStatus: ""
    readonly property bool animateSteve: plasmoid.configuration.animateSteve !== false
    property real lastToday: -1
    property bool recentChange: false
    property int steveFrame: 0
    property int rankTab: 0
    property int panelMode: 0
    property real uiScale: 1
    property var nowPlaying: null
    property int musicMiss: 0
    property real waveTick: 0
    // Cached derivations: Repeaters bind to these stable arrays instead
    // of calling filter/slice functions, which recreated every delegate
    // on every poll even when nothing had changed.
    property var quotaList: []
    property var activeList: []
    property string inactiveNames: ""
    property var totalsList: []
    property var topModels6: []
    property var rankList: []
    property real compactPctValue: -1
    property string compactLabel: "…"
    property string petGlyphText: ""
    property var localStatus: null
    property string reportTime: ""
    property string lastReportKey: ""
    property string lastLocalKey: ""
    property bool pendingRefresh: false
    property bool musicBusy: false
    property real optimisticUntil: 0
    property real seekSuppressUntil: 0
    property var lyricWindow: []
    property var searchResults: []
    property string searchError: ""
    property bool searchBusy: false
    property string searchSource: "spotify"
    // Search starts collapsed so cover/lyrics/footer are never squeezed;
    // expanding caps results below so layout height stays bounded.
    property bool searchExpanded: false
    property int volumePercent: -1
    property bool volumeMuted: false
    property bool volumeBusy: false
    property bool volumeDragging: false
    property int volumePending: -1
    property int volumeSent: -1
    property real volumeSuppressUntil: 0
    property real volumeLastPoll: 0
    function pollVolume() {
        if (root.volumeBusy || root.volumeDragging) return;
        root.volumeBusy = true;
        volumeExecutable.connectSource("/usr/bin/tokensteve --volume # " + Date.now());
    }
    // Dragging fires onMoved per step; spawning tokensteve+wpctl for
    // each one (plus poll write-back fighting the handle) was the
    // slider lag. Update locally at once, send trailing-throttled.
    function setVolume(pct) {
        root.volumePercent = pct;
        root.volumePending = pct;
        root.volumeSuppressUntil = Date.now() + 2000;
        volumeSendTimer.restart();
    }
    function flushVolume() {
        volumeSendTimer.stop();
        if (root.volumePending < 0
                || root.volumePending === root.volumeSent) return;
        root.volumeSent = root.volumePending;
        root.volumeSuppressUntil = Date.now() + 1500;
        seekExecutable.connectSource("/usr/bin/tokensteve --volume-set "
            + root.volumePending + " # " + Date.now());
    }
    Timer {
        id: volumeSendTimer
        interval: 130
        onTriggered: root.flushVolume()
    }
    function toggleMute() {
        root.volumeMuted = !root.volumeMuted;
        root.volumeSuppressUntil = Date.now() + 1500;
        seekExecutable.connectSource("/usr/bin/tokensteve --volume-mute # " + Date.now());
    }
    function runMusicSearch(q) {
        q = q.trim();
        if (q.length < 1) { root.searchResults = []; root.searchError = ""; return; }
        root.searchBusy = true;
        var esc = q.replace(/'/g, "'\\''");
        searchExecutable.connectSource("/usr/bin/tokensteve --music-search '" + esc + "' --source " + root.searchSource + " # " + Date.now());
    }
    function playSearchResult(uri) {
        var esc = uri.replace(/'/g, "'\\''");
        seekExecutable.connectSource("/usr/bin/tokensteve --music-play '" + esc + "' # " + Date.now());
        quickPollTimer.restart();
    }

    Component.onCompleted: {
        // Enable once; restart only when the watcher script is newer
        // than our marker (i.e. after a package upgrade), not on every
        // plasmashell start.
        talkExecutable.connectSource(
            "systemctl --user enable --now tokensteve-notify 2>/dev/null; "
            + "M=~/.cache/tokensteve/notify-marker; mkdir -p ~/.cache/tokensteve; "
            + "if [ /usr/lib/tokensteve/tokensteve-notify.sh -nt \"$M\" ]; then "
            + "systemctl --user restart tokensteve-notify 2>/dev/null; touch \"$M\"; fi");
    }
    property var lyricLines: []
    property string lyricTrack: ""
    property real localPosition: 0


    property string coverTrack: ""
    property string coverUrl: ""
    // Bounded per-track caches so A-B-A track switches do not refetch,
    // without growing for the whole plasmashell session.
    property var coverCache: ({})
    property var coverCacheOrder: []
    property var lyricCache: ({})
    property var lyricCacheOrder: []
    function cachePut(cache, order, key, value) {
        if (cache[key] === undefined) order.push(key);
        cache[key] = value;
        while (order.length > 8) delete cache[order.shift()];
    }
    function fetchCover() {
        if (!root.nowPlaying) return;
        if (root.nowPlaying.art) { root.coverUrl = root.nowPlaying.art; return; }
        var key = root.nowPlaying.artist + "|" + root.nowPlaying.title;
        if (key === root.coverTrack) return;
        root.coverTrack = key;
        if (root.coverCache[key] !== undefined) {
            root.coverUrl = root.coverCache[key];
            return;
        }
        root.coverUrl = "";
        var xhr = new XMLHttpRequest();
        var q = encodeURIComponent(root.nowPlaying.artist + " " + root.nowPlaying.title.replace(/\s*[\(\[].*$/, ""));
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (key !== root.coverTrack) return; // stale track response
            var url = "";
            if (xhr.status === 200) {
                try {
                    var d = JSON.parse(xhr.responseText);
                    if (d.results && d.results.length && d.results[0].artworkUrl100)
                        url = d.results[0].artworkUrl100.replace("100x100", "600x600");
                } catch (e) {}
            }
            root.coverUrl = url;
            root.cachePut(root.coverCache, root.coverCacheOrder, key, url);
        };
        xhr.open("GET", "https://itunes.apple.com/search?term=" + q + "&entity=song&limit=1");
        xhr.send();
    }

    function fetchLyrics() {
        if (!root.nowPlaying) return;
        var key = root.nowPlaying.artist + "|" + root.nowPlaying.title;
        if (key === root.lyricTrack) return;
        root.lyricTrack = key;
        if (root.lyricCache[key] !== undefined) {
            root.lyricLines = root.lyricCache[key];
            root.curLyric = -2;
            root.updateCurLyric();
            return;
        }
        root.lyricLines = [];
        root.rebuildLyricWindow();
        var artist = root.nowPlaying.artist.split(/\s*(?:,|&|\/|feat\.?|ft\.?|with)\s*/i)[0].trim();
        var title = root.nowPlaying.title
            .replace(/\s*[\(\[【].*$/, "")
            .replace(/\s+-\s+.*$/, "")
            .replace(/\s+(?:feat\.?|ft\.?|with)\s+.*$/i, "")
            .trim();
        var xhr = new XMLHttpRequest();
        var url = "https://lrclib.net/api/get?artist_name="
            + encodeURIComponent(artist)
            + "&track_name=" + encodeURIComponent(title);
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (key !== root.lyricTrack) return; // stale track response
            if (xhr.status === 200) {
                try {
                    var data = JSON.parse(xhr.responseText);
                    root.applyLyrics(key, data.syncedLyrics
                                     || data.plainLyrics || "");
                    return;
                } catch (e) {}
            }
            // Exact match missed (common with suffixes/features):
            // one search fallback, then cache the negative result so
            // A-B-A switches do not refetch a known miss.
            root.fetchLyricsSearch(key, artist, title);
        };
        xhr.open("GET", url);
        xhr.send();
    }

    function applyLyrics(key, text) {
        var lines = [];
        text.split("\n").forEach(function (line) {
            var m = line.match(/\[(\d+):(\d+(?:\.\d+)?)\]\s*(.*)/);
            if (m) {
                lines.push({ time: parseInt(m[1]) * 60 + parseFloat(m[2]),
                             text: m[3] });
            } else if (line.trim().length > 0) {
                lines.push({ time: -1, text: line.trim() });
            }
        });
        if (lines.length > 2000) lines = lines.slice(0, 2000);
        root.lyricLines = lines;
        root.cachePut(root.lyricCache, root.lyricCacheOrder, key, lines);
        root.curLyric = -2; // force window rebuild
        root.updateCurLyric();
    }

    function fetchLyricsSearch(key, artist, title) {
        var xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (key !== root.lyricTrack) return;
            if (xhr.status === 200) {
                try {
                    var results = JSON.parse(xhr.responseText);
                    var tl = title.toLowerCase(), al = artist.toLowerCase();
                    var best = null, bestScore = -1;
                    for (var i = 0; i < results.length; i++) {
                        var r = results[i];
                        if (!r.syncedLyrics && !r.plainLyrics) continue;
                        var rt = (r.trackName || "").toLowerCase();
                        var ra = (r.artistName || "").toLowerCase();
                        var score = (r.syncedLyrics ? 4 : 0)
                            + (rt === tl ? 4 : (rt.indexOf(tl) >= 0 || tl.indexOf(rt) >= 0 ? 2 : 0))
                            + (ra === al ? 2 : (ra.indexOf(al) >= 0 || al.indexOf(ra) >= 0 ? 1 : 0));
                        if (score > bestScore) { bestScore = score; best = r; }
                    }
                    if (best && bestScore >= 4) {
                        root.applyLyrics(key, best.syncedLyrics || best.plainLyrics);
                        return;
                    }
                } catch (e) {}
                root.applyLyrics(key, "");
                return;
            }
            // Transient failure (network/5xx): do not negative-cache,
            // clear the key so the next poll retries instead of
            // showing "找不到歌詞" for the rest of the session.
            if (xhr.status !== 404) { root.lyricTrack = ""; return; }
            root.applyLyrics(key, "");
        };
        xhr.open("GET", "https://lrclib.net/api/search?q="
                 + encodeURIComponent(artist + " " + title));
        xhr.send();
    }

    // Only ~7 lyric delegates exist at a time (was: one per line, up to
    // 2000, each with a MouseArea, instantiated on panel open).
    function rebuildLyricWindow() {
        var lines = root.lyricLines;
        var cur = root.curLyric;
        var start = cur < 0 ? 0 : Math.max(0, cur - 2);
        var end = cur < 0 ? Math.min(lines.length, 7)
                          : Math.min(lines.length, cur + 5);
        var win = [];
        for (var i = start; i < end; i++)
            win.push({ abs: i, time: lines[i].time, text: lines[i].text });
        root.lyricWindow = win;
    }

    property int curLyric: -1
    function updateCurLyric() {
        if (!root.nowPlaying || root.lyricLines.length === 0) {
            if (root.curLyric !== -1) {
                root.curLyric = -1;
                root.rebuildLyricWindow();
            }
            return;
        }
        var pos = root.localPosition;
        var lo = 0, hi = root.lyricLines.length - 1, idx = -1;
        while (lo <= hi) {
            var mid = (lo + hi) >> 1;
            var t = root.lyricLines[mid].time;
            if (t >= 0 && t <= pos) { idx = mid; lo = mid + 1; }
            else if (t < 0) { lo = mid + 1; }
            else { hi = mid - 1; }
        }
        if (idx !== root.curLyric) {
            root.curLyric = idx;
            root.rebuildLyricWindow();
        }
    }

    function fmtTime(seconds) {
        var s = Math.max(0, Math.floor(seconds || 0));
        return Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2);
    }

    property int speechIndex: 0
    property string speechText: ""
    property real lastQuotaPercent: -1
    property int swarmRemaining: 0
    property var toast: null
    property int toastAt: 0
    readonly property string swarmLevel: plasmoid.configuration.swarmLevel || "normal"

    function swarmCount() {
        if (!root.notifyRefill || root.swarmLevel === "off") return 0;
        if (root.swarmLevel === "swarm") return 5;
        if (root.swarmLevel === "insane") return 20;
        return 1;
    }

    function cycleSwarm() {
        var order = ["off", "normal", "swarm", "insane"];
        var next = order[(order.indexOf(root.swarmLevel) + 1) % order.length];
        plasmoid.configuration.swarmLevel = next;
        root.speechText = i18n("SWARM IT 檔位：%1", next);
    }
    readonly property bool voiceSteve: plasmoid.configuration.voiceSteve !== false
    readonly property bool notifyRefill: plasmoid.configuration.notifyRefill !== false

    function steveLines() {
        if (!root.report) return [i18n("還在讀紀錄，等我一下…")];
        var lines = [];
        var maxUsed = 0;
        root.quotaProviders().forEach(function (p) {
            p.rate_limits.forEach(function (l) {
                maxUsed = Math.max(maxUsed, l.used_percent);
            });
        });
        var todayTotal = root.report.totals.today.total;
        var score = maxUsed > 0 ? maxUsed
            : todayTotal >= 100000000 ? 95
            : todayTotal >= 50000000 ? 70
            : todayTotal >= 10000000 ? 50
            : todayTotal >= 1000000 ? 30
            : todayTotal > 0 ? 10 : 0;
        lines.push(score >= 100 ? i18n("SWARM IT!!! 額度用滿了，等重置")
            : score >= 90 ? i18n("算力不足… hushus，would you like fries with that?")
            : score >= 70 ? i18n("MORE AGENTS, MORE CODE, MORE TOKENS! 麥當勞打工預備")
            : score >= 50 ? i18n("API CALL!!! tokenmaxxing 中，MEGACOOK")
            : score >= 30 ? i18n("treasure or trash? 燒了再說")
            : score >= 10 ? i18n("算力不足？這叫 tokenminning，省著點")
            : i18n("usage 0：你還在用自己的腦想嗎？hushus"));
        lines.push(i18n("今天已經燒了 %1 token！",
                        root.fmt(root.report.totals.today.total)));
        if (root.report.top_models.length > 0) {
            var top = root.report.top_models[0];
            lines.push(i18n("燒最兇的是 %1，佔 %2%。",
                            top.label, top.share_30d_percent.toFixed(1)));
        }
        var codex = root.codexProvider;
        if (codex && codex.rate_limits.length > 0) {
            var limit = codex.rate_limits[0];
            lines.push(i18n("GPT %1額度用了 %2%。", limit.label,
                            Math.round(limit.used_percent)));
            if (limit.resets_at) {
                var mins = Math.max(0, Math.round(
                    (new Date(limit.resets_at) - new Date()) / 60000));
                lines.push(i18n("再 %1 小時 %2 分就重置，SWARM IT！",
                                Math.floor(mins / 60), mins % 60));
            }
        }
        lines.push(i18n("近 30 天總共 %1，繼續衝！",
                        root.fmt(root.report.totals["30d"].total)));
        return lines;
    }

    function steveTalk() {
        var lines = root.steveLines();
        root.speechText = lines[root.speechIndex % lines.length];
        root.speechIndex += 1;
        var safe = root.speechText.replace(/'/g, "");
        talkExecutable.connectSource(
            "notify-send -a TokenSteve -i /usr/share/plasma/plasmoids/org.tokensteve.widget/contents/images/steve.gif 'Steve' '" + safe + "'");
        if (root.voiceSteve) {
            talkExecutable.connectSource(
                "spd-say -l zh-TW '" + safe + "' 2>/dev/null || espeak-ng -v cmn '" + safe + "' 2>/dev/null || true");
        }
    }

    function watchQuota() {
        var codex = root.codexProvider;
        if (!codex || codex.rate_limits.length === 0) return;
        var used = codex.rate_limits[0].used_percent;
        if (root.lastQuotaPercent >= 50 && used <= 5) {
            root.swarmRemaining = root.swarmCount();
            if (root.swarmRemaining > 0) swarmTimer.restart();
        }
        root.lastQuotaPercent = used;
    }
    readonly property string petMode: plasmoid.configuration.petMode || "auto"

    function petGlyph() {
        if (root.petMode === "off") return "";
        if (root.petMode === "claw") return "\u{1F99E}";
        if (root.petMode === "steve") return "\u{26CF}";
        if (!root.report) return "\u{1F99E}";
        var claude = root.providerById("claude-code");
        if (claude && claude.periods.today.total > 0) return "\u{1F99E}";
        var top = root.report.top_models.length > 0
            ? root.report.top_models[0].label : "";
        if (top.indexOf("hermes-nous") === 0) return "\u{1FABD}";
        if (top.indexOf("deepseek") >= 0) return "\u{1F433}";
        if (top.indexOf("openai") === 0) return "\u{1F916}";
        if (top.indexOf("opencode") === 0) return "\u{26A1}";
        return "\u{1F99E}";
    }

    // Frame-cycled Steve (PNG frames, no GIF plugin dependency)
    Timer {
        interval: root.loading || root.recentChange ? 120
            : root.expanded ? 260 : 520
        running: root.animateSteve
            && (root.expanded || !root.nowPlaying || !root.coverUrl)
        repeat: true
        onTriggered: root.steveFrame = (root.steveFrame + 1) % 3
    }

    Plasmoid.icon: "tokensteve"
    toolTipMainText: i18n("TokenSteve")
    toolTipSubText: root.report
        ? i18n("今天 %1 tokens · 近 30 天 %2 tokens",
               root.fmt(root.report.totals.today.total),
               root.fmt(root.report.totals["30d"].total))
        : i18n("讀取中…")

    function fmt(value) {
        var n = Number(value || 0);
        if (n >= 1000000000) return (n / 1000000000).toFixed(2) + "B";
        if (n >= 1000000) return (n / 1000000).toFixed(2) + "M";
        if (n >= 1000) return (n / 1000).toFixed(1) + "k";
        return String(Math.round(n));
    }

    function providerById(pid) {
        if (!root.report) return null;
        for (var i = 0; i < root.report.providers.length; i++) {
            if (root.report.providers[i].id === pid) return root.report.providers[i];
        }
        return null;
    }

    function quotaProviders() {
        if (!root.report) return [];
        return root.report.providers.filter(function (p) {
            return p.rate_limits && p.rate_limits.length > 0;
        });
    }

    function activeProviders() {
        if (!root.report) return [];
        return root.report.providers.filter(function (p) {
            return p.periods["30d"].total > 0 || p.status === "error";
        });
    }

    function inactiveProviderNames() {
        if (!root.report) return "";
        return root.report.providers.filter(function (p) {
            return p.periods["30d"].total === 0 && p.status !== "error";
        }).map(function (p) { return p.name; }).join("、");
    }

    function clickFeedback() {
        if (Plasmoid.configuration.soundFeedback === false) return;
        talkExecutable.connectSource(
            "canberra-gtk-play -i button-pressed 2>/dev/null || "
            + "paplay /usr/share/sounds/freedesktop/stereo/button-pressed.oga 2>/dev/null || true");
    }
    function pctColor(pct) {
        if (pct >= 90) return "#ff453a";
        if (pct >= 75) return "#ff9f0a";
        if (pct >= 50) return "#ffd60a";
        if (pct >= 25) return "#a6e22e";
        return "#30d158";
    }
    function compactText() {
        if (!root.report) return "…";
        var mode = root.compactMode;
        if (mode === "codexLimit" && root.codexProvider
                && root.codexProvider.rate_limits.length > 0) {
            return Math.round(
                root.codexProvider.rate_limits[0].used_percent) + "%";
        }
        if (mode === "month") return root.fmt(root.report.totals["30d"].total);
        return root.fmt(root.report.totals.today.total);
    }
    function updateRankList() {
        root.assignDerived("rankList", root.report ? (root.rankTab === 0
            ? root.report.top_models
            : root.rankTab === 1
                ? root.report.top_places
                : root.report.top_sessions).slice(0, 5) : []);
    }
    property var derivedKeys: ({})
    function assignDerived(name, value) {
        // Reassigning a Repeater model rebuilds every delegate.
        // Token totals change most polls, but quota/rank/model lists
        // usually do not; only churn the ones that really changed.
        var key = JSON.stringify(value);
        if (root.derivedKeys[name] === key) return;
        root.derivedKeys[name] = key;
        root[name] = value;
    }
    function updateDerived() {
        root.assignDerived("quotaList", root.quotaProviders());
        root.assignDerived("activeList", root.activeProviders());
        root.inactiveNames = root.inactiveProviderNames();
        root.assignDerived("totalsList", root.report ? [
            { label: i18n("今天"), value: root.report.totals.today },
            { label: i18n("近 7 天"), value: root.report.totals["7d"] },
            { label: i18n("近 30 天"), value: root.report.totals["30d"] }
        ] : []);
        root.assignDerived("topModels6", root.report
            ? root.report.top_models.slice(0, 6) : []);
        root.compactPctValue = root.codexProvider
            && root.codexProvider.rate_limits.length > 0
            ? root.codexProvider.rate_limits[0].used_percent : -1;
        root.compactLabel = root.compactText();
        root.petGlyphText = root.petGlyph();
        root.updateRankList();
    }
    onCompactModeChanged: root.compactLabel = root.compactText()
    onPetModeChanged: root.petGlyphText = root.petGlyph()
    onPanelModeChanged: if (root.expanded) root.pollMusic()

    function refresh(force) {
        if (root.loading) {
            if (force) root.pendingRefresh = true;
            return;
        }
        root.loading = true;
        var command = "/usr/bin/tokensteve --json" + (force ? " --refresh" : "")
            + (root.expanded ? "" : " --no-local");
        executable.connectSource(command);
    }

    Plasma5Support.DataSource {
        id: executable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            executable.disconnectSource(sourceName);
            root.loading = false;
            var raw = data["stdout"] || "";
            try {
                var localAt = raw.indexOf(',"local":');
                var setupAt = raw.indexOf(',"needs_setup"');
                var key = raw.replace(/"generated_at":"[^"]*"/, "");
                if (localAt >= 0 && setupAt > localAt)
                    key = key.slice(0, localAt) + key.slice(setupAt);
                // Local probes (RAM/GPU/Ollama) update on their own
                // property so they never churn the whole card tree.
                if (localAt >= 0 && setupAt > localAt) {
                    var local = JSON.parse(
                        raw.slice(localAt + 9, setupAt));
                    var localKey = JSON.stringify(local).replace(
                        /"ram_used":\d+/, function (m) {
                            return '"ram_used":' + Math.round(
                                parseInt(m.slice(11)) / 104857600);
                        });
                    if (localKey !== root.lastLocalKey) {
                        root.lastLocalKey = localKey;
                        root.localStatus = local;
                    }
                }
                var timeMatch = raw.match(/"generated_at":"([^"]*)"/);
                if (timeMatch)
                    root.reportTime = timeMatch[1].replace("T", " ").slice(0, 19);
                if (key === root.lastReportKey && root.report) {
                    root.errorText = "";
                } else {
                    root.lastReportKey = key;
                    root.report = JSON.parse(raw);
                    root.codexProvider = root.providerById("codex");
                    root.updateDerived();
                    root.watchQuota();
                    var today = root.report.totals.today.total;
                    if (root.lastToday >= 0 && today > root.lastToday) {
                        root.recentChange = true;
                        changeTimer.restart();
                    }
                    root.lastToday = today;
                    root.errorText = "";
                }
            } catch (e) {
                root.errorText = i18n("後端輸出無法解析，請在終端執行 tokensteve 檢查");
            }
            if (root.pendingRefresh) {
                root.pendingRefresh = false;
                root.refresh(true);
            }
        }
    }

    Plasma5Support.DataSource {
        id: updateExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            updateExecutable.disconnectSource(sourceName);
            var stdout = data["stdout"] || "";
            if (sourceName.indexOf("--check-update") !== -1) {
                try { root.updateInfo = JSON.parse(stdout); } catch (e) {}
            } else {
                root.updating = false;
                root.updateStatus = stdout.trim().split("\n").pop() || "";
                root.refresh(true);
            }
        }
    }

    Plasma5Support.DataSource {
        id: talkExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            talkExecutable.disconnectSource(sourceName);
        }
    }

    Plasma5Support.DataSource {
        id: seekExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            seekExecutable.disconnectSource(sourceName);
        }
    }
    Plasma5Support.DataSource {
        id: searchExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            searchExecutable.disconnectSource(sourceName);
            root.searchBusy = false;
            try {
                var d = JSON.parse(data["stdout"] || "{}");
                root.searchResults = (d.spotify || []).concat(d.local || []);
                root.searchError = d.error || (root.searchResults.length === 0 ? "找不到結果" : "");
            } catch (e) { root.searchError = "搜尋失敗：後端無回應（/usr/bin/tokensteve --music-search）"; }
        }
    }
    Plasma5Support.DataSource {
        id: volumeExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            volumeExecutable.disconnectSource(sourceName);
            root.volumeBusy = false;
            if (root.volumeDragging
                    || Date.now() < root.volumeSuppressUntil) return;
            try {
                var d = JSON.parse(data["stdout"] || "{}");
                if (d.percent >= 0) { root.volumePercent = d.percent; root.volumeMuted = !!d.muted; }
            } catch (e) {}
        }
    }
    function pollMusic() {
        if (root.musicBusy) return;
        root.musicBusy = true;
        // Collapsed pill needs title/status only: skip the third
        // playerctl spawn (position) until the panel is open.
        var tail = root.expanded
            ? "if [ -n \"$P\" ]; then printf '%s\t%s\n' \"$P\" \"$(playerctl -p \"${P%%\t*}\" position 2>/dev/null)\"; else printf '\\n'; fi;"
            : "printf '%s\n' \"$P\";";
        musicExecutable.connectSource(
            "# " + Date.now() + "\nP=$(playerctl -p spotify metadata --format '{{playerName}}\t{{status}}\t{{title}}\t{{artist}}\t{{mpris:artUrl}}\t{{mpris:length}}' 2>/dev/null); [ -z \"$P\" ] && P=$(playerctl metadata --format '{{playerName}}\t{{status}}\t{{title}}\t{{artist}}\t{{mpris:artUrl}}\t{{mpris:length}}' 2>/dev/null); " + tail + " IFS= read -r N < ~/.cache/tokensteve/notification.json 2>/dev/null; printf '%s' \"$N\"");
    }

    Plasma5Support.DataSource {
        id: musicExecutable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            musicExecutable.disconnectSource(sourceName);
            root.musicBusy = false;
            var raw = data["stdout"] || "";
            var nl = raw.indexOf("\n");
            var stdout = (nl >= 0 ? raw.slice(0, nl) : raw).trim();
            // Toast JSON rides along after the music line (one spawn).
            if (nl >= 0) {
                try {
                    var n = JSON.parse(raw.slice(nl + 1) || "{}");
                    if (n.at && n.at !== root.toastAt) {
                        root.toastAt = n.at;
                        root.toast = n;
                        toastTimer.restart();
                    }
                } catch (e) {}
            }
            if (stdout.length === 0) {
                root.musicMiss = (root.musicMiss || 0) + 1;
                if (root.musicMiss >= 6) root.nowPlaying = null;
                return;
            }
            root.musicMiss = 0;
            var parts = stdout.split("\t");
            if (parts.length >= 6) {
                var pos = parts.length >= 7
                    ? (parseFloat(parts[6]) || 0) : root.localPosition;
                var np = root.nowPlaying;
                var sameTrack = np && np.player === parts[0]
                    && np.title === parts[2] && np.artist === parts[3]
                    && np.art === parts[4];
                var status = parts[1];
                if (sameTrack && Date.now() < root.optimisticUntil)
                    status = np.status;
                if (sameTrack && np.status === status) {
                    if (status !== "Playing"
                            || (Date.now() >= root.seekSuppressUntil
                                && Math.abs(pos - root.localPosition) > 1.5)) {
                        root.localPosition = pos;
                        root.updateCurLyric();
                    }
                    return;
                }
                root.nowPlaying = {
                    player: parts[0], status: status, title: parts[2],
                    artist: parts[3], art: parts[4],
                    position: pos,
                    length: (parseFloat(parts[5]) || 0) / 1000000
                };
                if (!sameTrack || Date.now() >= root.seekSuppressUntil)
                    root.localPosition = pos;
                root.updateCurLyric();
                root.fetchLyrics();
                root.fetchCover();
            }
        }
    }

    Timer {
        // Music page / collapsed pill: ~1s track-change reaction.
        // Token page: toast/pill hidden, poll lazily.
        interval: root.expanded
            ? (root.panelMode === 1 ? 800 : 4000)
            : (root.nowPlaying ? 2000 : 4000)
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: { root.pollMusic(); if (root.expanded && root.panelMode === 1 && Date.now() - root.volumeLastPoll > 4000) { root.volumeLastPoll = Date.now(); root.pollVolume(); } }
    }
    Timer {
        id: quickPollTimer
        interval: 350
        onTriggered: {
            if (root.musicBusy) quickPollTimer.restart();
            else root.pollMusic();
        }
    }

    Timer {
        id: swarmTimer
        interval: 1200
        repeat: true
        onTriggered: {
            if (root.swarmRemaining <= 0) {
                swarmTimer.stop();
                return;
            }
            root.swarmRemaining -= 1;
            talkExecutable.connectSource(
                "notify-send -a TokenSteve -i /usr/share/plasma/plasmoids/org.tokensteve.widget/contents/images/steve.gif 'SWARM IT' '5 小時額度已重置，衝啊！'");
            root.speechText = i18n("SWARM IT！額度回滿了！");
        }
    }

    Timer {
        id: toastTimer
        interval: 3800
        onTriggered: root.toast = null
    }

    Timer {
        interval: 160
        running: !root.expanded && root.nowPlaying !== null
            && root.nowPlaying.status === "Playing"
        repeat: true
        onTriggered: root.waveTick += 160
    }
    // Quota countdowns must tick with wall time even when the
    // report itself is unchanged (binding had no time dependency,
    // so "約 5 小時後" froze until the model happened to rebuild).
    property int clockTick: 0
    Timer {
        interval: 30000
        running: root.expanded && root.panelMode === 0
        repeat: true
        onTriggered: root.clockTick += 1
    }

    Timer {
        interval: 250
        running: root.expanded && root.panelMode === 1
            && root.nowPlaying !== null
            && root.nowPlaying.status === "Playing"
        repeat: true
        onTriggered: { root.localPosition += 0.25; root.updateCurLyric(); }
    }

    property real lastUpdateCheck: 0
    function checkUpdate() {
        var now = Date.now();
        if (now - root.lastUpdateCheck < 30 * 60000) return;
        root.lastUpdateCheck = now;
        updateExecutable.connectSource(
            "/usr/bin/tokensteve --check-update --json");
    }

    Timer {
        interval: 6 * 60 * 60000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: { root.lastUpdateCheck = 0; root.checkUpdate(); }
    }

    Timer {
        id: changeTimer
        interval: 6000
        onTriggered: root.recentChange = false
    }

    // Live polling: 8s on the Token page, 30s elsewhere (collapsed
    // pill / music page). Quota TTL is 60s in the backend and remote
    // APIs cache 10 min, so this mainly picks up local CLI logs.
    Timer {
        interval: root.expanded && root.panelMode === 0 ? 8000 : 30000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh(false)
    }

    onExpandedChanged: {
        if (expanded) {
            root.refresh(false);
            root.checkUpdate();
        }
        root.pollMusic();
    }

    compactRepresentation: MouseArea {
        Layout.fillWidth: false
        Layout.fillHeight: true
        Layout.topMargin: 0
        Layout.bottomMargin: 0
        Layout.leftMargin: 0
        Layout.rightMargin: 0
        Layout.minimumWidth: pill.implicitWidth
        Layout.preferredWidth: pill.implicitWidth
        Layout.maximumWidth: pill.implicitWidth
        onClicked: { root.expanded = !root.expanded; root.clickFeedback(); }

        Rectangle {
            id: pill
            anchors.fill: parent
            anchors.topMargin: -10
            anchors.bottomMargin: -10
            radius: height / 2
            color: "#000000"
            border.width: 0
            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: parent.height / 2
                color: "#000000"
            }
            implicitWidth: Math.min(pillRow.implicitWidth + 40, root.toast ? 460 : 640)
            implicitHeight: 56
            clip: true
            // Tokamak motion: spring without bounce. In Qt, a lower
            // damping value comes to rest faster (more damping).
            Behavior on implicitWidth {
                SpringAnimation { spring: 9.0; damping: 0.28; epsilon: 0.5 }
            }
            Behavior on implicitHeight {
                SpringAnimation { spring: 4.2; damping: 0.16; epsilon: 0.1 }
            }

            // Frost specular: restrained top light, not a glossy slab.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                visible: root.materialIntensity > 0
                gradient: Gradient {
                    GradientStop { position: 0.0
                        color: Qt.rgba(1, 1, 1,
                            0.45 * root.materialIntensity) }
                    GradientStop { position: 0.45
                        color: Qt.rgba(1, 1, 1,
                            0.06 * root.materialIntensity) }
                    GradientStop { position: 0.75; color: "transparent" }
                }
            }
            Rectangle {
                anchors.top: parent.top
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width * 0.72
                height: 1
                visible: root.materialIntensity > 0
                color: Qt.rgba(1, 1, 1, 0.65 * root.materialIntensity)
            }

            RowLayout {
                id: pillRow
                anchors.centerIn: parent
                spacing: 10
                Rectangle {
                    Layout.preferredWidth: pill.height
                    Layout.preferredHeight: pill.height
                    radius: pill.height / 2
                    clip: true
                    color: "transparent"
                    Image {
                        anchors.fill: parent
                        asynchronous: true
                        cache: true
                        source: root.nowPlaying && root.coverUrl
                            ? root.coverUrl
                            : Qt.resolvedUrl("../images/steve-" + root.steveFrame + ".png")
                        fillMode: Image.PreserveAspectCrop
                        smooth: false
                        sourceSize.width: 128
                        sourceSize.height: 128
                    }
                }
                PlasmaComponents.Label {
                    visible: root.showLabel
                    text: root.toast
                        ? (root.toast.app + " · " + root.toast.summary).slice(0, 42)
                            + ((root.toast.app + root.toast.summary).length > 40
                                ? "…" : "")
                        : root.nowPlaying
                            ? root.nowPlaying.title : root.compactLabel
                    elide: Text.ElideRight
                    Layout.maximumWidth: root.toast ? 260 : 480
                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.3
                    font.bold: true
                    color: "#ffffff"
                }
                Row {
                    visible: root.nowPlaying !== null
                        && root.nowPlaying.status === "Playing"
                    height: 16
                    spacing: 2
                    Repeater {
                        model: 5
                        delegate: Rectangle {
                            width: 3.5
                            radius: 2
                            color: "#1ed760"
                            anchors.verticalCenter: parent.verticalCenter
                            height: 7 + 6 * Math.abs(Math.sin(
                                root.waveTick / 280 + index * 1.35))
                                + 3 * Math.abs(Math.sin(
                                root.waveTick / 130 + index * 2.1))
                        }
                    }
                }
                Canvas {
                    id: pctRing
                    visible: root.compactPctValue >= 0
                    width: pill.height - 6
                    height: pill.height - 6
                    anchors.verticalCenter: parent.verticalCenter
                    property real pct: Math.max(0, root.compactPctValue)
                    onPctChanged: requestPaint()
                    onPaint: {
                        var ctx = getContext("2d");
                        ctx.clearRect(0, 0, width, height);
                        ctx.lineWidth = 3;
                        ctx.strokeStyle = Qt.rgba(1, 1, 1, 0.18);
                        ctx.beginPath();
                        ctx.arc(width/2, height/2, width/2 - 2, 0, Math.PI*2);
                        ctx.stroke();
                        ctx.strokeStyle = root.pctColor(pct);
                        ctx.lineCap = "round";
                        ctx.beginPath();
                        ctx.arc(width/2, height/2, width/2 - 2,
                                -Math.PI/2,
                                -Math.PI/2 + Math.PI*2 * Math.min(100, pct)/100);
                        ctx.stroke();
                    }
                }
                PlasmaComponents.Label {
                    visible: root.nowPlaying !== null
                        && plasmoid.configuration.showPctText !== false
                    text: root.compactLabel
                    color: root.compactPctValue >= 0
                        ? root.pctColor(root.compactPctValue) : "#ffd23d"
                    font.bold: true
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }
            }
        }
    }

    fullRepresentation: PlasmaExtras.Representation {
        collapseMarginsHint: true
        Layout.preferredWidth: root.panelMode === 1 ? 760 : Kirigami.Units.gridUnit * 38
        Layout.preferredHeight: root.panelMode === 1 ? 500 : Kirigami.Units.gridUnit * 46
        Layout.minimumWidth: Kirigami.Units.gridUnit * 24
        Layout.minimumHeight: Kirigami.Units.gridUnit * 16

        header: Item {
            implicitHeight: 64
            Rectangle {
                anchors.fill: parent
                // Music page keeps its approved pure-black surface.
                color: root.panelMode === 1 ? "#000000" : root.frostColor
            }
            RowLayout {
                anchors.fill: parent
                spacing: 8
                Image {
                    source: Qt.resolvedUrl("../images/steve-" + root.steveFrame + ".png")
                    fillMode: Image.PreserveAspectFit
                    smooth: false
                    sourceSize.width: 88
                    sourceSize.height: 88
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { root.clickFeedback(); root.steveTalk(); }
                    }
                    PlasmaComponents.ToolTip.text: i18n("點 Steve 跟她說話")
                    PlasmaComponents.ToolTip.visible: false
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    PlasmaExtras.Heading {
                        level: 2
                        text: i18n("TokenSteve")
                    }
                    PlasmaComponents.Label {
                        visible: false
                        text: i18n("AI token 用量")
                        opacity: root.secondaryOpacity
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                }
                Item {
                    visible: root.petGlyphText.length > 0
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    PlasmaComponents.Label {
                        id: petLabel
                        anchors.centerIn: parent
                        text: root.petGlyphText
                        font.pointSize: 22
                        SequentialAnimation on y {
                            running: root.expanded && root.animateSteve
                            loops: Animation.Infinite
                            NumberAnimation { to: -6; duration: 280; easing.type: Easing.OutQuad }
                            NumberAnimation { to: 0; duration: 280; easing.type: Easing.InQuad }
                        }
                        SequentialAnimation on rotation {
                            running: root.expanded && root.animateSteve
                            loops: Animation.Infinite
                            NumberAnimation { to: -12; duration: 280 }
                            NumberAnimation { to: 12; duration: 280 }
                            NumberAnimation { to: 0; duration: 200 }
                        }
                    }
                }
                Rectangle {
                    radius: 18
                    color: "transparent"
                    border.width: 0
                    implicitWidth: modeRow.implicitWidth + 8
                    implicitHeight: 40
                    RowLayout {
                        id: modeRow
                        anchors.centerIn: parent
                        spacing: 2
                    Repeater {
                        model: [i18n("Token"), i18n("音樂")]
                        delegate: PlasmaComponents.Button {
                            text: modelData
                            checkable: true
                            Layout.preferredWidth: 76
                            contentItem: PlasmaComponents.Label {
                                text: parent.text
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                color: parent.checked ? "#000000" : "#ffffff"
                                font.bold: parent.checked
                            }
                            checked: root.panelMode === index
                            flat: true
                            // Veil adaptation: inactive controls recede.
                            opacity: checked || hovered ? 1 : 0.82
                            Layout.minimumHeight: 32
                            scale: down ? 0.96 : 1
                            Behavior on scale {
                                NumberAnimation { duration: 120 }
                            }
                            background: Rectangle {
                                id: modeGlaze
                                radius: 16
                                color: parent.checked
                                    ? "#ffffff"
                                    : parent.hovered
                                        ? Qt.rgba(1, 1, 1, 0.12)
                                        : "transparent"
                                border.width: parent.checked ? 1 : 0
                                border.color: Qt.rgba(1, 1, 1,
                                    0.35 * root.materialIntensity)
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 16
                                    visible: modeGlaze.parent.checked
                                        || modeGlaze.parent.hovered
                                    gradient: Gradient {
                                        GradientStop { position: 0.0
                                            color: Qt.rgba(1, 1, 1,
                                                (modeGlaze.parent.checked
                                                    ? 0.38 : 0.18)
                                                * root.materialIntensity) }
                                        GradientStop { position: 0.5
                                            color: Qt.rgba(1, 1, 1,
                                                0.06 * root.materialIntensity) }
                                        GradientStop { position: 1.0
                                            color: "transparent" }
                                    }
                                }
                            }
                            onClicked: { root.panelMode = index; root.clickFeedback(); }
                        }
                    }
                    }
                }
                PlasmaComponents.BusyIndicator {
                    running: root.loading
                    visible: root.loading
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                }
                PlasmaComponents.ToolButton {
                    icon.name: "view-refresh"
                    text: i18n("重新整理")
                    display: PlasmaComponents.AbstractButton.IconOnly
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    onClicked: { root.refresh(true); root.clickFeedback(); }
                    PlasmaComponents.ToolTip.text: text
                    PlasmaComponents.ToolTip.visible: hovered
                }
            }
        }

        footer: Item {
            visible: root.panelMode === 1
            implicitHeight: root.panelMode === 1 ? 96 : 0
            Rectangle { anchors.fill: parent; color: "#000000"
                Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: Qt.rgba(1,1,1,0.18) } }
            ColumnLayout {
                anchors.fill: parent; anchors.margins: 10; spacing: 2
                RowLayout {
                    Layout.fillWidth: true; spacing: 8
                    PlasmaComponents.Label { text: root.nowPlaying ? root.fmtTime(root.localPosition) : "0:00"; color: "#ffffff" }
                    Rectangle {
                        id: footerSeek; Layout.fillWidth: true; height: 28; color: "transparent"
                        Rectangle { anchors.verticalCenter: parent.verticalCenter; width: parent.width; height: 4; radius: 2; color: Qt.rgba(1,1,1,0.25) }
                        Rectangle { anchors.verticalCenter: parent.verticalCenter; height: 4; radius: 2; color: "#ffffff"
                            width: parent.width * (root.nowPlaying && root.nowPlaying.length > 0 ? Math.min(1, root.localPosition / root.nowPlaying.length) : 0) }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; preventStealing: true
                            onReleased: function(mouse) {
                                if (!root.nowPlaying || root.nowPlaying.length <= 0) return;
                                var target = mouse.x / footerSeek.width * root.nowPlaying.length;
                                root.localPosition = target; root.seekSuppressUntil = Date.now() + 1500;
                                seekExecutable.connectSource("playerctl -p " + root.nowPlaying.player + " position " + target.toFixed(1) + " # " + Date.now());
                            } }
                    }
                    PlasmaComponents.Label { text: root.nowPlaying ? root.fmtTime(root.nowPlaying.length) : "0:00"; color: Qt.rgba(1,1,1,0.78) }
                }
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter; spacing: 28
                    PlasmaComponents.ToolButton { icon.name: "media-skip-backward"; flat: true; enabled: root.nowPlaying !== null
                        Layout.preferredWidth: 52; Layout.preferredHeight: 52
                        onClicked: { seekExecutable.connectSource("playerctl -p " + root.nowPlaying.player + " previous # " + Date.now()); quickPollTimer.restart(); root.clickFeedback(); } }
                    PlasmaComponents.ToolButton { flat: true; enabled: root.nowPlaying !== null
                        icon.name: root.nowPlaying && root.nowPlaying.status === "Playing" ? "media-playback-pause" : "media-playback-start"
                        Layout.preferredWidth: 60; Layout.preferredHeight: 60
                        onClicked: { var np = root.nowPlaying; np.status = np.status === "Playing" ? "Paused" : "Playing";
                            root.optimisticUntil = Date.now() + 1500; root.nowPlaying = np;
                            seekExecutable.connectSource("playerctl -p " + np.player + " play-pause # " + Date.now()); root.clickFeedback(); } }
                    PlasmaComponents.ToolButton { icon.name: "media-skip-forward"; flat: true; enabled: root.nowPlaying !== null
                        Layout.preferredWidth: 52; Layout.preferredHeight: 52
                        onClicked: { seekExecutable.connectSource("playerctl -p " + root.nowPlaying.player + " next # " + Date.now()); quickPollTimer.restart(); root.clickFeedback(); } }
                }
            }
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: -16
            // Frost for Token; approved pure black for Music.
            color: root.panelMode === 1 ? "#000000" : root.frostColor
            radius: 0
            border.width: 0
            border.color: root.panelMode === 1
                ? Qt.rgba(1, 1, 1, 0.22 * root.materialIntensity)
                : root.frostBorder
            Rectangle {
                anchors.fill: parent
                radius: 0
                visible: root.materialIntensity > 0
                gradient: Gradient {
                    GradientStop { position: 0.0
                        color: Qt.rgba(1, 1, 1,
                            0.14 * root.materialIntensity) }
                    GradientStop { position: 0.28
                        color: Qt.rgba(1, 1, 1,
                            0.04 * root.materialIntensity) }
                    GradientStop { position: 0.55; color: "transparent" }
                }
            }
        }

        Image {
            anchors.fill: parent
            visible: root.panelMode === 1 && root.nowPlaying !== null
                && root.coverUrl
            source: root.nowPlaying ? root.coverUrl : ""
            asynchronous: true
            cache: true
            fillMode: Image.PreserveAspectCrop
            // FIX: background cover must stay visible; 0.10 under a 0.86-0.92
            // black overlay rendered it effectively invisible (~1%).
            opacity: 0.55
            sourceSize.width: 520
            sourceSize.height: 300
            smooth: true
        }
        Rectangle {
            anchors.fill: parent
            visible: root.panelMode === 1 && root.nowPlaying !== null
                && root.coverUrl
            gradient: Gradient {
                orientation: Gradient.Horizontal
                // Darker under controls (left) and lyrics (right), lighter
                // in the middle so the cover reads as a background image.
                GradientStop { position: 0.0; color: Qt.rgba(0, 0, 0, 0.78) }
                GradientStop { position: 0.5; color: Qt.rgba(0, 0, 0, 0.62) }
                GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.72) }
            }
        }

        Flickable {
            id: flick
            onWidthChanged: root.uiScale = Math.max(0.75,
                Math.min(1.6, width / 760))
            anchors.fill: parent
            contentWidth: width
            contentHeight: (root.panelMode === 0 ? column.implicitHeight
                : musicColumn.implicitHeight) + 16
            clip: true

            ColumnLayout {
                id: column
                y: 0
                visible: root.panelMode === 0
                width: flick.width - 32
                x: 16
                spacing: 20

                SteveCard {
                    visible: root.report !== null && root.report.needs_setup
                    PlasmaExtras.Heading { level: 3; text: i18n("首次設定") }
                    PlasmaComponents.Label {
                        text: i18n("還沒設定 API key 與更新通道，點下面開始，依序填入即可跳過。")
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                        color: Qt.rgba(1, 1, 1, 0.7)
                    }
                    PlasmaComponents.Button {
                        text: i18n("開始設定")
                        onClicked: talkExecutable.connectSource(
                            "konsole -e tokensteve --setup 2>/dev/null || xterm -e tokensteve --setup")
                    }
                }

                SteveCard {
                    visible: root.speechText.length > 0
                    PlasmaComponents.Label {
                        text: "\u{1F4AC} " + root.speechText
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                        font.bold: true
                    }
                }

                PlasmaComponents.Label {
                    visible: root.errorText.length > 0
                    text: root.errorText
                    color: Kirigami.Theme.negativeTextColor
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
                PlasmaComponents.Label {
                    visible: !root.report && root.errorText.length === 0
                    text: i18n("讀取本機紀錄中…")
                }

                // Update banner
                SteveCard {
                    visible: root.updateInfo !== null
                        && root.updateInfo.update_available === true
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            PlasmaComponents.Label {
                                text: root.updateInfo
                                    ? i18n("TokenSteve %1 可用", root.updateInfo.latest) : ""
                                font.bold: true
                            }
                            PlasmaComponents.Label {
                                visible: root.updateStatus.length > 0
                                text: root.updateStatus
                                opacity: root.secondaryOpacity
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                        }
                        PlasmaComponents.Button {
                            text: root.updating ? i18n("更新中…") : i18n("立即更新")
                            enabled: !root.updating
                            Layout.minimumHeight: 44
                            onClicked: {
                                root.updating = true;
                                root.updateStatus = "";
                                updateExecutable.connectSource(
                                    "/usr/bin/tokensteve --self-update");
                            }
                        }
                    }
                }

                // Totals card
                SteveCard {
                    visible: root.report !== null
                    GridLayout {
                        Layout.fillWidth: true
                        columns: 3
                        columnSpacing: 16
                        Repeater {
                            model: root.totalsList
                            delegate: ColumnLayout {
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                spacing: 2
                                PlasmaComponents.Label {
                                    text: modelData.label
                                    opacity: root.secondaryOpacity
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                                PlasmaComponents.Label {
                                    text: root.fmt(modelData.value.total)
                                    font.bold: true
                                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.9
                                }
                                PlasmaComponents.Label {
                                    visible: modelData.value.cost_usd > 0
                                    text: "$" + modelData.value.cost_usd.toFixed(2)
                                    opacity: root.secondaryOpacity
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                            }
                        }
                    }
                }

                // Donut: model share (dashboard style)
                SteveCard {
                    visible: root.report !== null && root.localStatus !== null
                    PlasmaExtras.Heading { level: 3; text: i18n("本地模型") }
                    PlasmaComponents.Label {
                        visible: root.localStatus && root.localStatus.gpu
                        text: root.localStatus && root.localStatus.gpu
                            ? root.localStatus.gpu.name + " · VRAM "
                              + root.localStatus.gpu.vram_used_mb + "/"
                              + root.localStatus.gpu.vram_total_mb + " MB · GPU "
                              + root.localStatus.gpu.util_percent + "%" : ""
                        color: "#ffffff"
                    }
                    PlasmaComponents.Label {
                        text: root.localStatus
                            ? "RAM " + (root.localStatus.ram_used / 1073741824).toFixed(1)
                              + "/" + (root.localStatus.ram_total / 1073741824).toFixed(1)
                              + " GB" : ""
                        color: Qt.rgba(1, 1, 1, 0.55)
                    }
                    Repeater {
                        model: root.localStatus
                            ? root.localStatus.ollama_models : []
                        delegate: PlasmaComponents.Label {
                            text: "\u25CF " + modelData.name + " · "
                                + (modelData.size_vram / 1073741824).toFixed(1)
                                + " GB VRAM"
                            color: "#ffffff"
                        }
                    }
                    PlasmaComponents.Label {
                        visible: !root.localStatus
                            || root.localStatus.ollama_models.length === 0
                        text: i18n("Ollama 無載入中的模型")
                        color: Qt.rgba(1, 1, 1, 0.35)
                    }
                }

                SteveCard {
                    visible: root.report !== null
                        && root.report.top_models.length > 0
                    PlasmaExtras.Heading {
                        level: 3
                        text: i18n("模型佔比（30 天）")
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 20
                        Item {
                            Layout.preferredWidth: 150
                            Layout.preferredHeight: 150
                            Canvas {
                                id: donut
                                anchors.fill: parent
                                property var palette: ["#6c5ce7", "#3d8bfd",
                                    "#ff8a3d", "#2ed3a6", "#b45cff", "#ffd23d"]
                                onPaint: {
                                    var ctx = getContext("2d");
                                    ctx.reset();
                                    if (!root.report) return;
                                    var entries = root.report.top_models.slice(0, 6);
                                    var cx = width / 2, cy = height / 2;
                                    var r = Math.min(width, height) / 2 - 4;
                                    var start = -Math.PI / 2;
                                    for (var i = 0; i < entries.length; i++) {
                                        var sweep = Math.PI * 2
                                            * entries[i].share_30d_percent / 100;
                                        ctx.beginPath();
                                        ctx.moveTo(cx, cy);
                                        ctx.arc(cx, cy, r, start, start + sweep);
                                        ctx.closePath();
                                        ctx.fillStyle = palette[i % palette.length];
                                        ctx.fill();
                                        start += sweep;
                                    }
                                    ctx.beginPath();
                                    ctx.arc(cx, cy, r * 0.58, 0, Math.PI * 2);
                                    ctx.fillStyle = "rgba(29,33,41,0.94)";
                                    ctx.fill();
                                }
                                Connections {
                                    target: root
                                    function onReportChanged() { donut.requestPaint(); }
                                }
                                Component.onCompleted: requestPaint()
                            }
                            ColumnLayout {
                                anchors.centerIn: parent
                                spacing: 0
                                PlasmaComponents.Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: root.report
                                        ? root.fmt(root.report.totals["30d"].total) : ""
                                    font.bold: true
                                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.3
                                }
                                PlasmaComponents.Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: i18n("30 天總量")
                                    opacity: root.secondaryOpacity
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 8
                            Repeater {
                                model: root.topModels6
                                delegate: RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Rectangle {
                                        width: 10
                                        height: 10
                                        radius: 3
                                        color: ["#6c5ce7", "#3d8bfd", "#ff8a3d",
                                                "#2ed3a6", "#b45cff", "#ffd23d"][index % 6]
                                    }
                                    PlasmaComponents.Label {
                                        text: modelData.label
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    }
                                    PlasmaComponents.Label {
                                        text: modelData.share_30d_percent.toFixed(1) + "%"
                                        font.bold: true
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    }
                                }
                            }
                        }
                    }
                }

                // Provider quota cards (GPT / Claude / Gemini / ...)
                Repeater {
                    model: root.quotaList
                    delegate: SteveCard {
                    PlasmaExtras.Heading {
                        level: 3
                        text: {
                            return modelData.name + i18n(" 額度")
                                + (modelData.plan ? " (" + modelData.plan + ")" : "");
                        }
                    }
                    Repeater {
                        model: modelData.rate_limits
                        delegate: ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            RowLayout {
                                Layout.fillWidth: true
                                PlasmaComponents.Label {
                                    text: modelData.label
                                    Layout.fillWidth: true
                                }
                                PlasmaComponents.Label {
                                    text: Math.round(modelData.used_percent) + "%"
                                    font.bold: true
                                    color: root.pctColor(modelData.used_percent)
                                }
                            }
                            PlasmaComponents.Label {
                                visible: modelData.resets_at !== null
                                    && modelData.resets_at !== undefined
                                text: {
                                    if (!modelData.resets_at) return "";
                                    var tick = root.clockTick; // re-eval per minute-ish
                                    var reset = new Date(modelData.resets_at);
                                    var mins = Math.round(
                                        (reset - new Date()) / 60000);
                                    var when = modelData.resets_at
                                        .replace("T", " ").slice(5, 16);
                                    var src = modelData.source === "session"
                                        ? i18n(" · 本機快照 %1",
                                            (modelData.snapshot_at || "")
                                                .replace("T", " ").slice(5, 16))
                                        : "";
                                    if (mins <= 0)
                                        return i18n("%1 已到重置時間，等待更新%2",
                                                    when, src);
                                    return i18n("%1 重置（約 %2 小時 %3 分後）%4",
                                                when, Math.floor(mins / 60),
                                                mins % 60, src);
                                }
                                opacity: root.secondaryOpacity
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                height: 6
                                radius: 3
                                color: Qt.rgba(Kirigami.Theme.textColor.r,
                                               Kirigami.Theme.textColor.g,
                                               Kirigami.Theme.textColor.b, 0.15)
                                Rectangle {
                                    width: parent.width
                                        * Math.min(1, modelData.used_percent / 100)
                                    height: parent.height
                                    radius: 3
                                    color: root.pctColor(modelData.used_percent)
                                }
                            }
                        }
                    }
                    }
                }

                // Ranking tabs: models / places / sessions
                SteveCard {
                    visible: root.report !== null
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: [i18n("模型"), i18n("專案"), i18n("Session")]
                            delegate: PlasmaComponents.Button {
                                text: modelData
                                checkable: true
                                checked: root.rankTab === index
                                flat: true
                                opacity: checked || hovered ? 1 : 0.82
                                Layout.fillWidth: true
                                Layout.minimumHeight: 44
                                background: Rectangle {
                                    id: rankGlaze
                                    radius: 10
                                    color: parent.checked ? root.glazeChecked
                                        : parent.hovered ? root.glazeHover
                                        : Qt.rgba(1, 1, 1, 0.04)
                                    border.width: 1
                                    border.color: parent.checked
                                        ? Qt.rgba(root.accent.r, root.accent.g,
                                                  root.accent.b,
                                                  0.25 + 0.35 * root.materialIntensity)
                                        : Qt.rgba(1, 1, 1, 0.08)
                                    Rectangle {
                                        anchors.top: parent.top
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.topMargin: 1
                                        anchors.leftMargin: 12
                                        anchors.rightMargin: 12
                                        height: 1
                                        color: Qt.rgba(1, 1, 1,
                                            (rankGlaze.parent.checked ? 0.35 : 0.12)
                                            * root.materialIntensity)
                                    }
                                }
                                onClicked: { root.rankTab = index; root.updateRankList(); root.clickFeedback(); }
                            }
                        }
                    }
                    Repeater {
                        model: root.rankList
                        delegate: ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                PlasmaComponents.Label {
                                    text: (index + 1) + ". " + modelData.label
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                    font.bold: true
                                }
                                PlasmaComponents.Label {
                                    text: root.fmt(modelData.periods["30d"].total)
                                        + " · " + modelData.share_30d_percent.toFixed(1) + "%"
                                }
                            }
                            PlasmaComponents.Label {
                                text: modelData.provider
                                    + i18n(" · 今天 ") + root.fmt(modelData.periods.today.total)
                                    + (modelData.detail && modelData.detail !== modelData.label
                                        ? " · " + modelData.detail : "")
                                opacity: root.secondaryOpacity
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                height: 5
                                radius: 3
                                color: Qt.rgba(Kirigami.Theme.textColor.r,
                                               Kirigami.Theme.textColor.g,
                                               Kirigami.Theme.textColor.b, 0.12)
                                Rectangle {
                                    width: parent.width
                                        * Math.min(1, modelData.share_30d_percent / 100)
                                    height: parent.height
                                    radius: 3
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0; color: root.accent }
                                        GradientStop { position: 1
                                            color: Qt.lighter(root.accent, 1.35) }
                                    }
                                    Behavior on width {
                                        NumberAnimation {
                                            duration: 250
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Providers card
                SteveCard {
                    visible: root.report !== null
                    PlasmaExtras.Heading { level: 3; text: i18n("各來源") }
                    Repeater {
                        model: root.activeList
                        delegate: ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            Rectangle {
                                visible: index > 0
                                Layout.fillWidth: true
                                height: 1
                                color: Qt.rgba(Kirigami.Theme.textColor.r,
                                               Kirigami.Theme.textColor.g,
                                               Kirigami.Theme.textColor.b, 0.08)
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                PlasmaComponents.Label {
                                    text: modelData.name
                                    font.bold: true
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                                PlasmaComponents.Label {
                                    text: root.fmt(modelData.periods.today.total)
                                    font.bold: true
                                }
                            }
                            PlasmaComponents.Label {
                                text: i18n("7 天 ") + root.fmt(modelData.periods["7d"].total)
                                    + i18n(" · 30 天 ") + root.fmt(modelData.periods["30d"].total)
                                    + (modelData.note.length > 0 ? " · " + modelData.note : "")
                                opacity: root.secondaryOpacity
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                            Repeater {
                                model: (modelData.models || []).slice(0, 3)
                                delegate: PlasmaComponents.Label {
                                    text: "  " + modelData.label + " — "
                                        + root.fmt(modelData.periods["30d"].total)
                                        + " (" + modelData.share_30d_percent.toFixed(1) + "%)"
                                    opacity: 0.85
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                }
                            }
                        }
                    }
                }

                PlasmaComponents.Label {
                    visible: root.inactiveNames.length > 0
                    text: root.inactiveNames + i18n("：近 30 天無紀錄或未設定")
                    opacity: root.secondaryOpacity
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }

                PlasmaComponents.Label {
                    visible: root.report !== null
                    text: root.reportTime
                        ? i18n("更新於 %1 · 本機紀錄＋已設定的 Admin API",
                               root.reportTime)
                        : ""
                    opacity: root.secondaryOpacity
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }
            }

            RowLayout {
                id: musicColumn
                visible: root.panelMode === 1
                width: flick.width - 40
                x: 20
                y: 8
                spacing: 24

                ColumnLayout {
                    Layout.fillWidth: false
                    Layout.preferredWidth: (flick.width - 56) * 0.60
                    Layout.alignment: Qt.AlignTop
                    spacing: 16
                    RowLayout {
                        spacing: 6
                        Repeater {
                            model: [{k:"spotify",t:"Spotify"},{k:"local",t:"本地"},{k:"all",t:"全部"}]
                            delegate: PlasmaComponents.Button {
                                Layout.preferredHeight: 40
                                text: modelData.t
                                checkable: true
                                checked: root.searchSource === modelData.k
                                onClicked: { root.searchSource = modelData.k; root.runMusicSearch(musicSearchField.text); }
                            }
                        }
                        PlasmaComponents.Button {
                            Layout.preferredHeight: 40
                            Layout.minimumWidth: 72
                            checkable: true
                            checked: root.searchExpanded
                            text: root.searchExpanded
                                ? i18n("搜尋 ▴") : i18n("搜尋 ▾")
                            onClicked: {
                                root.searchExpanded = !root.searchExpanded;
                                if (root.searchExpanded)
                                    musicSearchField.forceActiveFocus();
                            }
                        }
                    }
                    PlasmaComponents.TextField {
                        id: musicSearchField
                        visible: root.searchExpanded
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.searchExpanded ? 44 : 0
                        placeholderText: i18n("搜尋音樂（Spotify / 本地）")
                        onTextChanged: searchDebounce.restart()
                        onAccepted: root.runMusicSearch(text)
                        Timer {
                            id: searchDebounce
                            interval: 450
                            onTriggered: root.runMusicSearch(musicSearchField.text)
                        }
                    }
                    PlasmaComponents.Label {
                        visible: root.searchExpanded
                            && (root.searchBusy || root.searchError.length > 0)
                        text: root.searchBusy ? i18n("搜尋中…") : root.searchError
                        color: Qt.rgba(1, 1, 1, 0.5)
                        font.pixelSize: 11 * root.uiScale
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                    Repeater {
                        model: root.searchExpanded
                            ? root.searchResults.slice(0, 4) : []
                        delegate: Rectangle {
                            Layout.fillWidth: true
                            height: 40 * root.uiScale
                            radius: 8
                            color: resultMouse.containsMouse
                                ? Qt.rgba(1, 1, 1, 0.12) : "transparent"
                            ColumnLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                spacing: 0
                                PlasmaComponents.Label {
                                    text: (modelData.source === "spotify" ? "▶ " : "♪ ")
                                        + modelData.title
                                    color: "#ffffff"
                                    font.pixelSize: 13 * root.uiScale
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                PlasmaComponents.Label {
                                    text: modelData.artist
                                        + (modelData.duration_ms > 0
                                            ? "  " + root.fmtTime(modelData.duration_ms / 1000)
                                            : "  本地")
                                    color: Qt.rgba(1, 1, 1, 0.5)
                                    font.pixelSize: 11 * root.uiScale
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                            }
                            MouseArea {
                                id: resultMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.playSearchResult(modelData.uri)
                            }
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        PlasmaComponents.Button {
                            Layout.preferredHeight: 40
                            text: root.volumeMuted ? i18n("取消靜音") : i18n("靜音")
                            onClicked: root.toggleMute()
                        }
                        PlasmaComponents.Slider {
                            id: volumeSlider
                            Layout.fillWidth: true
                            Layout.preferredHeight: 40
                            from: 0; to: 100; stepSize: 1
                            value: root.volumePercent >= 0 ? root.volumePercent : 0
                            enabled: root.volumePercent >= 0
                            onPressedChanged: {
                                root.volumeDragging = pressed;
                                if (!pressed) root.flushVolume();
                            }
                            onMoved: root.setVolume(Math.round(value))
                        }
                        PlasmaComponents.Label {
                            text: root.volumePercent >= 0
                                ? (root.volumeMuted ? i18n("靜音") : root.volumePercent + "%")
                                : "--"
                            color: Qt.rgba(1, 1, 1, 0.7)
                            font.pixelSize: 12 * root.uiScale
                        }
                    }
                    PlasmaComponents.Label {
                        visible: !root.nowPlaying
                        text: i18n("沒有偵測到播放中的音樂（Spotify 或其他 MPRIS 播放器）")
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                    RowLayout {
                        visible: root.nowPlaying !== null
                        Layout.fillWidth: true
                        Layout.preferredHeight: 96 * root.uiScale
                        Layout.minimumHeight: 96 * root.uiScale
                        z: 2
                        spacing: 16
                        Rectangle {
                            Layout.preferredWidth: 96 * root.uiScale
                            Layout.preferredHeight: 96 * root.uiScale
                            Layout.minimumWidth: 96 * root.uiScale
                            Layout.minimumHeight: 96 * root.uiScale
                            Layout.maximumWidth: 96 * root.uiScale
                            Layout.maximumHeight: 96 * root.uiScale
                            Layout.alignment: Qt.AlignVCenter
                            radius: 12
                            clip: true
                            color: "#000000"
                            border.width: 1
                            border.color: Qt.rgba(1, 1, 1, 0.25)
                            Image {
                                anchors.fill: parent
                                anchors.margins: 1
                                asynchronous: true
                                cache: true
                                source: root.nowPlaying ? root.coverUrl : ""
                                // FIX: complete cover, never crop artwork.
                                fillMode: Image.PreserveAspectFit
                                sourceSize.width: 256
                                sourceSize.height: 256
                            }
                            PlasmaComponents.Label {
                                anchors.centerIn: parent
                                visible: !root.nowPlaying || !root.coverUrl
                                text: "\u266A"
                                font.pixelSize: 40
                                color: Qt.rgba(1, 1, 1, 0.4)
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            PlasmaComponents.Label {
                                text: root.nowPlaying ? root.nowPlaying.title : ""
                                font.family: "Inter, Noto Sans CJK TC, sans-serif"
                                font.weight: Font.DemiBold
                                font.pixelSize: 17 * root.uiScale
                                color: "#ffffff"
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                            PlasmaComponents.Label {
                                text: root.nowPlaying
                                    ? root.nowPlaying.artist : ""
                                font.family: "Inter, Noto Sans CJK TC, sans-serif"
                                font.pixelSize: 13 * root.uiScale
                                color: Qt.rgba(1, 1, 1, 0.78)
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                            RowLayout {
                                spacing: 5
                                Kirigami.Icon {
                                    source: root.nowPlaying
                                        && root.nowPlaying.player === "spotify"
                                        ? "spotify" : "audio-x-generic"
                                    Layout.preferredWidth: 14 * root.uiScale
                                    Layout.preferredHeight: 14 * root.uiScale
                                    opacity: 0.7
                                }
                                PlasmaComponents.Label {
                                    text: root.nowPlaying
                                        ? (root.nowPlaying.player === "spotify"
                                            ? "Spotify"
                                            : root.nowPlaying.player) : ""
                                    font.family: "Inter, Noto Sans CJK TC, sans-serif"
                                    font.pixelSize: 11 * root.uiScale
                                    color: Qt.rgba(1, 1, 1, 0.4)
                                }
                            }
                            PlasmaComponents.Label {
                                visible: false
                                text: root.nowPlaying
                                    ? root.fmtTime(root.localPosition) + " / "
                                        + root.fmtTime(root.nowPlaying.length) : ""
                                opacity: root.secondaryOpacity
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                            }
                        }
                    }
                    Rectangle {
                        id: seekBar
                        visible: false
                        Layout.fillWidth: true
                        height: 28
                        color: "transparent"
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: 4
                            radius: 2
                            color: Qt.rgba(1, 1, 1, 0.2)
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            preventStealing: true
                            onPressed: function (mouse) { seekTo(mouse.x, false); }
                            onPositionChanged: function (mouse) {
                                if (pressed) seekTo(mouse.x, false);
                            }
                            onReleased: function (mouse) { seekTo(mouse.x, true); }
                            function seekTo(x, commit) {
                                var mouse = { x: x };
                                if (!root.nowPlaying
                                        || root.nowPlaying.length <= 0)
                                    return;
                                var target = mouse.x / seekBar.width
                                    * root.nowPlaying.length;
                                root.localPosition = target;
                                if (commit) {
                                    root.seekSuppressUntil = Date.now() + 1500;
                                    seekExecutable.connectSource(
                                        "playerctl -p "
                                        + root.nowPlaying.player
                                        + " position " + target.toFixed(1)
                                        + " # " + Date.now());
                                }
                            }
                        }
                        Rectangle {
                            width: parent.width * (root.nowPlaying
                                && root.nowPlaying.length > 0
                                ? Math.min(1, root.localPosition
                                               / root.nowPlaying.length) : 0)
                            height: 4
                            anchors.verticalCenter: parent.verticalCenter
                            radius: 2
                            color: "#ffffff"
                        }
                    }
                    PlasmaComponents.Label {
                        visible: false
                        Layout.alignment: Qt.AlignRight
                        text: root.nowPlaying
                            ? "-" + root.fmtTime(Math.max(0,
                                root.nowPlaying.length - root.localPosition))
                            : ""
                        opacity: root.secondaryOpacity
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                    RowLayout {
                        visible: false
                        Layout.alignment: Qt.AlignHCenter
                        spacing: 36
                        PlasmaComponents.ToolButton {
                            icon.name: "media-skip-backward"
                            flat: true
                            Layout.preferredWidth: 64 * root.uiScale
                            Layout.preferredHeight: 64 * root.uiScale
                            onClicked: { seekExecutable.connectSource(
                                "playerctl -p " + root.nowPlaying.player
                                + " previous # " + Date.now());
                                quickPollTimer.restart();
                                root.clickFeedback(); }
                        }
                        PlasmaComponents.ToolButton {
                            icon.name: root.nowPlaying
                                && root.nowPlaying.status === "Playing"
                                ? "media-playback-pause" : "media-playback-start"
                            flat: true
                            Layout.preferredWidth: 72 * root.uiScale
                            Layout.preferredHeight: 72 * root.uiScale
                            onClicked: {
                                var np = root.nowPlaying;
                                np.status = np.status === "Playing"
                                    ? "Paused" : "Playing";
                                root.optimisticUntil = Date.now() + 1500;
                                root.nowPlaying = np;
                                seekExecutable.connectSource(
                                    "playerctl -p " + np.player
                                    + " play-pause # " + Date.now());
                                root.clickFeedback();
                            }
                        }
                        PlasmaComponents.ToolButton {
                            icon.name: "media-skip-forward"
                            flat: true
                            Layout.preferredWidth: 64 * root.uiScale
                            Layout.preferredHeight: 64 * root.uiScale
                            onClicked: { seekExecutable.connectSource(
                                "playerctl -p " + root.nowPlaying.player
                                + " next # " + Date.now());
                                quickPollTimer.restart();
                                root.clickFeedback(); }
                        }
                    }
                }

                ColumnLayout {
                    visible: root.nowPlaying !== null
                    Layout.fillWidth: false
                    Layout.preferredWidth: (flick.width - 56) * 0.38
                    Layout.alignment: Qt.AlignTop
                    spacing: 8
                    PlasmaComponents.Label {
                        visible: root.lyricLines.length === 0
                        text: i18n("找不到歌詞")
                        Layout.alignment: Qt.AlignHCenter
                        color: Qt.rgba(1, 1, 1, 0.78)
                    }
                    Repeater {
                        model: root.lyricWindow
                        delegate: PlasmaComponents.Label {
                            property int cur: root.curLyric
                            property bool isCur: modelData.abs === cur
                            text: modelData.text
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                            font.family: "Inter, Noto Sans CJK TC, sans-serif"
                            font.weight: isCur
                                ? Font.DemiBold : Font.Normal
                            font.pixelSize: (isCur ? 18 : 15) * root.uiScale
                            color: isCur
                                ? "#ffffff" : Qt.rgba(1, 1, 1, 0.78)
                            opacity: isCur ? 1
                                : Math.max(0.6, 1 - Math.abs(modelData.abs - cur) * 0.12)
                            layer.enabled: isCur
                            layer.effect: DropShadow {
                                radius: 12
                                samples: 17
                                color: Qt.rgba(1, 1, 1,
                                    isCur
                                        ? 0.9 * root.materialIntensity : 0)
                                horizontalOffset: 0
                                verticalOffset: 0
                            }
                            Behavior on opacity {
                                NumberAnimation { duration: 180
                                    easing.type: Easing.OutCubic }
                            }
                            MouseArea {
                                anchors.fill: parent
                                preventStealing: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.localPosition = modelData.time;
                                    root.seekSuppressUntil = Date.now() + 1500;
                                    seekExecutable.connectSource(
                                        "playerctl -p "
                                        + root.nowPlaying.player
                                        + " position "
                                        + modelData.time.toFixed(2)
                                        + " # " + Date.now());
                                    root.clickFeedback();
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
