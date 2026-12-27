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
    readonly property color accent: "#ff7a1a"
    readonly property real secondaryOpacity: 0.72
    readonly property int refreshMinutes: plasmoid.configuration.refreshMinutes || 5
    readonly property string compactMode: plasmoid.configuration.compactMode || "today"
    readonly property bool showLabel: plasmoid.configuration.showLabel !== false
    property var codexProvider: null
    property var updateInfo: null
    property bool updating: false
    property string updateStatus: 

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
            AnimatedImage {
                source: Qt.resolvedUrl("../images/steve.gif")
                playing: root.animateSteve
                speed: root.loading || root.recentChange ? 1.6 : 0.55
                fillMode: Image.PreserveAspectFit
                Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                Layout.preferredHeight: Kirigami.Units.iconSizes.medium
                SequentialAnimation on y {
                    running: root.animateSteve
                    loops: Animation.Infinite
                    NumberAnimation { from: 0; to: -2; duration: 420; easing.type: Easing.InOutQuad }
                    NumberAnimation { from: -2; to: 0; duration: 420; easing.type: Easing.InOutQuad }
                }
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
        Layout.preferredWidth: Kirigami.Units.gridUnit * 26
        Layout.preferredHeight: Kirigami.Units.gridUnit * 34
        Layout.minimumWidth: Kirigami.Units.gridUnit * 20
        Layout.minimumHeight: Kirigami.Units.gridUnit * 20

        header: PlasmaExtras.PlasmoidHeading {
            RowLayout {
                anchors.fill: parent
                spacing: 8
                AnimatedImage {
                    source: Qt.resolvedUrl("../images/steve.gif")
                    playing: root.animateSteve
                    speed: root.loading || root.recentChange ? 1.6 : 0.55
                    fillMode: Image.PreserveAspectFit
                    Layout.preferredWidth: 40
                    Layout.preferredHeight: 40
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
                width: flick.width
                spacing: 16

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
                                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.6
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

                // Ranking cards: models / places / sessions
                Repeater {
                    model: root.report ? [
                        { title: i18n("燒最兇的模型（30 天）"), entries: root.report.top_models },
                        { title: i18n("燒最兇的地方／專案（30 天）"), entries: root.report.top_places },
                        { title: i18n("燒最兇的 session（30 天）"), entries: root.report.top_sessions }
                    ] : []
                    delegate: SteveCard {
                        visible: modelData.entries.length > 0
                        PlasmaExtras.Heading { level: 3; text: modelData.title }
                        Repeater {
                            model: (modelData.entries || []).slice(0, 5)
                            delegate: ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    PlasmaComponents.Label {
                                        text: modelData.label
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
                                    height: 4
                                    radius: 2
                                    color: Qt.rgba(Kirigami.Theme.textColor.r,
                                                   Kirigami.Theme.textColor.g,
                                                   Kirigami.Theme.textColor.b, 0.12)
                                    Rectangle {
                                        width: parent.width
                                            * Math.min(1, modelData.share_30d_percent / 100)
                                        height: parent.height
                                        radius: 2
                                        color: root.accent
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
                        model: root.report ? root.report.providers : []
                        delegate: ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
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
