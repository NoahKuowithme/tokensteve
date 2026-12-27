// Themed card: glass / navy / orange / light.
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami

Rectangle {
    id: card
    default property alias content: inner.data
    property alias spacing: inner.spacing

    readonly property string themeName:
        (Plasmoid.configuration.theme || "black") === "light"
            ? "black" : (Plasmoid.configuration.theme || "black")
    readonly property var palette: ({
        "black":  { top: "#2c2c2e", mid: "#1c1c1e", bottom: "#161618",
                    border: Qt.rgba(1, 1, 1, 0.08),
                    highlight: Qt.rgba(1, 1, 1, 0.14), radius: 24 },
        "glass":  { top: Qt.rgba(0.55, 0.65, 0.95, 0.16),
                    mid: Qt.rgba(0.35, 0.45, 0.80, 0.10),
                    bottom: Qt.rgba(0.20, 0.28, 0.55, 0.14),
                    border: Qt.rgba(1, 1, 1, 0.22),
                    highlight: Qt.rgba(1, 1, 1, 0.45), radius: 20 },
        "navy":   { top: "#1b2740", mid: "#182238", bottom: "#141d30",
                    border: "#2a3752", highlight: Qt.rgba(1, 1, 1, 0.10),
                    radius: 16 },
        "orange": { top: "#26221f", mid: "#211d1a", bottom: "#1c1917",
                    border: Qt.rgba(1, 0.48, 0.10, 0.35),
                    highlight: Qt.rgba(1, 0.48, 0.10, 0.55), radius: 16 },
        "light":  { top: "#ffffff", mid: "#f5f5f7", bottom: "#ececf0",
                    border: Qt.rgba(0, 0, 0, 0.10),
                    highlight: Qt.rgba(1, 1, 1, 0.9), radius: 16 }
    })[themeName] || ({
        top: "#2c2c2e", mid: "#1c1c1e", bottom: "#161618",
        border: Qt.rgba(1, 1, 1, 0.08),
        highlight: Qt.rgba(1, 1, 1, 0.14), radius: 24 })

    Layout.fillWidth: true
    radius: palette.radius
    gradient: Gradient {
        GradientStop { position: 0.0; color: card.palette.top }
        GradientStop { position: 0.5; color: card.palette.mid }
        GradientStop { position: 1.0; color: card.palette.bottom }
    }
    border.width: 1
    border.color: palette.border
    implicitHeight: inner.implicitHeight + 32

    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: 1
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        height: 1
        radius: 1
        color: card.palette.highlight
    }

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: 16
        spacing: 12
    }
}
