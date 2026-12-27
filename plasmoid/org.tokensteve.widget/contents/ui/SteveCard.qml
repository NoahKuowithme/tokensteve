// Grouped-inset card, Apple HIG style: 12pt radius, 12pt inset, hairline border.
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    id: card
    default property alias content: inner.data
    property alias spacing: inner.spacing

    Layout.fillWidth: true
    radius: 16
    color: "#182238"
    border.width: 1
    border.color: "#2a3752"
    implicitHeight: inner.implicitHeight + 32

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: 16
        spacing: 12
    }
}
