// Themed card. Default "black" value is now Tokamak Pastel: opaque,
// lightly accent-tinted, restrained top light. Other themes are legacy
// alternatives kept for comparison.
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
    readonly property color accent: Kirigami.Theme.highlightColor
    readonly property real materialIntensity:
        (Plasmoid.configuration.glassIntensity === undefined
            ? 60 : Plasmoid.configuration.glassIntensity) / 100
    readonly property var palette: ({
        "black":  { top: Qt.rgba(0.125 + card.accent.r * 0.05,
                                 0.135 + card.accent.g * 0.05,
                                 0.165 + card.accent.b * 0.05, 1),
                    mid: Qt.rgba(0.110 + card.accent.r * 0.045,
                                 0.120 + card.accent.g * 0.045,
                                 0.150 + card.accent.b * 0.045, 1),
                    bottom: Qt.rgba(0.095 + card.accent.r * 0.04,
                                    0.105 + card.accent.g * 0.04,
                                    0.135 + card.accent.b * 0.04, 1),
                    border: Qt.rgba(card.accent.r, card.accent.g,
                                    card.accent.b, 0.18),
                    highlight: Qt.rgba(1, 1, 1,
                                       0.30 * card.materialIntensity),
                    radius: 20 },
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
        top: Qt.rgba(0.125 + card.accent.r * 0.05,
                     0.135 + card.accent.g * 0.05,
                     0.165 + card.accent.b * 0.05, 1),
        mid: Qt.rgba(0.110 + card.accent.r * 0.045,
                     0.120 + card.accent.g * 0.045,
                     0.150 + card.accent.b * 0.045, 1),
        bottom: Qt.rgba(0.095 + card.accent.r * 0.04,
                        0.105 + card.accent.g * 0.04,
                        0.135 + card.accent.b * 0.04, 1),
        border: Qt.rgba(card.accent.r, card.accent.g, card.accent.b, 0.18),
        highlight: Qt.rgba(1, 1, 1, 0.30 * card.materialIntensity),
        radius: 20 })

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
