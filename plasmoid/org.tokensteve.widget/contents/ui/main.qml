// TokenSteve — KDE Plasma 6 panel widget.
// Design: Apple HIG aligned (see DESIGN.md): 44pt hit targets, 8pt spacing
// grid, grouped-inset cards, secondary text at 72% for 4.5:1 contrast,
// accent orange only for graphical bars, no high-frequency animation.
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

PlasmoidItem {
    id: root

    property var report: null
    property bool loading: false
    property string errorText: ""
    readonly property string themeName: plasmoid.configuration.theme || "glass"
    readonly property color accent: themeName === "orange" ? "#ff7a1a"
        : themeName === "light" ? "#0071e3" : "#6c5ce7"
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
    property int speechIndex: 0
    property string speechText: ""
    property real lastQuotaPercent: -1
    readonly property bool voiceSteve: plasmoid.configuration.voiceSteve !== false
    readonly property bool notifyRefill: plasmoid.configuration.notifyRefill !== false

    function steveLines() {
        if (!root.report) return [i18n("還在讀紀錄，等我一下…")];
        var lines = [];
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
        if (root.notifyRefill && root.lastQuotaPercent >= 50 && used <= 5) {
            talkExecutable.connectSource(
                "notify-send -a TokenSteve -i /usr/share/plasma/plasmoids/org.tokensteve.widget/contents/images/steve.gif 'SWARM IT' 'GPT 5 小時額度已重置！'");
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
        interval: root.loading || root.recentChange ? 90 : 260
        running: root.animateSteve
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

    function compactText() {
        if (!root.report) return "…";
        var mode = root.compactMode;
        if (mode === "codexLimit") {
            var codex = root.providerById("codex");
            if (codex && codex.rate_limits.length > 0) {
                return Math.round(codex.rate_limits[0].used_percent) + "%";
            }
        }
        if (mode === "month") return root.fmt(root.report.totals["30d"].total);
        return root.fmt(root.report.totals.today.total);
    }

    function refresh(force) {
        if (root.loading) return;
        root.loading = true;
        var command = "/usr/bin/tokensteve --json" + (force ? " --refresh" : "");
        executable.connectSource(command);
    }

    Plasma5Support.DataSource {
        id: executable
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            executable.disconnectSource(sourceName);
            root.loading = false;
            try {
                root.report = JSON.parse(data["stdout"] || "");
                root.codexProvider = root.providerById("codex");
                root.watchQuota();
                var today = root.report.totals.today.total;
                if (root.lastToday >= 0 && today > root.lastToday) {
                    root.recentChange = true;
                    changeTimer.restart();
                }
                root.lastToday = today;
                root.errorText = "";
            } catch (e) {
                root.errorText = i18n("後端輸出無法解析，請在終端執行 tokensteve 檢查");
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

    Timer {
        interval: 6 * 60 * 60000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: updateExecutable.connectSource(
            "/usr/bin/tokensteve --check-update --json")
    }

    Timer {
        id: changeTimer
        interval: 6000
        onTriggered: root.recentChange = false
    }

    // Live polling: 15s while expanded, 30s in panel.
    // Remote API results are cached 10 min in the backend, so this
    // mainly picks up local CLI logs in near real time.
    Timer {
        interval: root.expanded ? 15000 : 30000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh(false)
    }

    onExpandedChanged: if (expanded) root.refresh(false)

    compactRepresentation: MouseArea {
        Layout.minimumWidth: compactRow.implicitWidth
        Layout.minimumHeight: compactRow.implicitHeight
        onClicked: root.expanded = !root.expanded

        RowLayout {
            id: compactRow
            anchors.fill: parent
            spacing: 4
            Image {
                source: Qt.resolvedUrl("../images/steve-" + root.steveFrame + ".png")
                fillMode: Image.PreserveAspectFit
                smooth: false
                Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                Layout.preferredHeight: Kirigami.Units.iconSizes.medium
            }
            PlasmaComponents.Label {
                visible: root.showLabel
                text: root.compactText()
                font.bold: true
                color: root.recentChange ? root.accent : Kirigami.Theme.textColor
            }
        }
    }

    fullRepresentation: PlasmaExtras.Representation {
        Layout.preferredWidth: Kirigami.Units.gridUnit * 30
        Layout.preferredHeight: Kirigami.Units.gridUnit * 40
        Layout.minimumWidth: Kirigami.Units.gridUnit * 20
        Layout.minimumHeight: Kirigami.Units.gridUnit * 20

        header: PlasmaExtras.PlasmoidHeading {
            RowLayout {
                anchors.fill: parent
                spacing: 8
                Image {
                    source: Qt.resolvedUrl("../images/steve-" + root.steveFrame + ".png")
                    fillMode: Image.PreserveAspectFit
                    smooth: false
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.steveTalk()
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
                        text: i18n("AI token 用量")
                        opacity: root.secondaryOpacity
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                }
                Item {
                    visible: root.petGlyph().length > 0
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    PlasmaComponents.Label {
                        id: petLabel
                        anchors.centerIn: parent
                        text: root.petGlyph()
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
                PlasmaComponents.BusyIndicator {
                    running: root.loading
                    visible: root.loading
                    Layout.preferredWidth: 24
                    Layout.preferredHeight: 24
                }
                PlasmaComponents.ToolButton {
                    icon.name: "view-refresh"
                    text: i18n("重新整理")
                    display: PlasmaComponents.AbstractButton.IconOnly
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    onClicked: root.refresh(true)
                    PlasmaComponents.ToolTip.text: text
                    PlasmaComponents.ToolTip.visible: hovered
                }
            }
        }

        Flickable {
            id: flick
            anchors.fill: parent
            contentWidth: width
            contentHeight: column.implicitHeight
            clip: true

            ColumnLayout {
                id: column
                width: flick.width - 32
                x: 16
                spacing: 20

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
                            model: root.report ? [
                                { label: i18n("今天"), value: root.report.totals.today },
                                { label: i18n("近 7 天"), value: root.report.totals["7d"] },
                                { label: i18n("近 30 天"), value: root.report.totals["30d"] }
                            ] : []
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
                                    ctx.fillStyle = "rgba(24,34,56,0.85)";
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
                                model: root.report
                                    ? root.report.top_models.slice(0, 6) : []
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

                // Codex rate-limit card
                SteveCard {
                    visible: root.codexProvider !== null
                        && root.codexProvider.rate_limits.length > 0
                    PlasmaExtras.Heading {
                        level: 3
                        text: {
                            var codex = root.codexProvider;
                            return i18n("Codex 額度") + (codex && codex.plan
                                ? " (" + codex.plan + ")" : "");
                        }
                    }
                    Repeater {
                        model: root.codexProvider
                            ? root.codexProvider.rate_limits : []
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
                                    color: modelData.used_percent >= 90
                                        ? Kirigami.Theme.negativeTextColor
                                        : modelData.used_percent >= 70
                                            ? Kirigami.Theme.neutralTextColor
                                            : Kirigami.Theme.textColor
                                }
                            }
                            PlasmaComponents.Label {
                                visible: modelData.resets_at !== null
                                    && modelData.resets_at !== undefined
                                text: {
                                    if (!modelData.resets_at) return "";
                                    var reset = new Date(modelData.resets_at);
                                    var mins = Math.max(0, Math.round(
                                        (reset - new Date()) / 60000));
                                    var when = modelData.resets_at
                                        .replace("T", " ").slice(5, 16);
                                    return i18n("%1 重置（約 %2 小時 %3 分後）",
                                                when, Math.floor(mins / 60),
                                                mins % 60);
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
                                    color: modelData.used_percent >= 90
                                        ? Kirigami.Theme.negativeTextColor
                                        : root.accent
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
                                Layout.fillWidth: true
                                Layout.minimumHeight: 40
                                onClicked: root.rankTab = index
                            }
                        }
                    }
                    Repeater {
                        model: root.report ? (root.rankTab === 0
                            ? root.report.top_models
                            : root.rankTab === 1
                                ? root.report.top_places
                                : root.report.top_sessions).slice(0, 5) : []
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
                                        GradientStop { position: 0; color: "#6c5ce7" }
                                        GradientStop { position: 1; color: "#3d8bfd" }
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
                        model: root.activeProviders()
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
                    visible: root.inactiveProviderNames().length > 0
                    text: root.inactiveProviderNames() + i18n("：近 30 天無紀錄或未設定")
                    opacity: root.secondaryOpacity
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }

                PlasmaComponents.Label {
                    visible: root.report !== null
                    text: root.report
                        ? i18n("更新於 %1 · 本機紀錄＋已設定的 Admin API",
                               root.report.generated_at.replace("T", " ").slice(0, 19))
                        : ""
                    opacity: root.secondaryOpacity
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }
            }
        }
    }
}
