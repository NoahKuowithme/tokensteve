// Grouped-inset card, Apple HIG style: 12pt radius, 12pt inset, hairline border.
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    id: card
    default property alias content: inner.data
    property alias spacing: inner.spacing

    Layout.fillWidth: true
    radius: 12
    color: Kirigami.Theme.alternateBackgroundColor
    border.width: 1
    border.color: Qt.rgba(Kirigami.Theme.textColor.r,
                          Kirigami.Theme.textColor.g,
                          Kirigami.Theme.textColor.b, 0.08)
    implicitHeight: inner.implicitHeight + 24

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: 12
        spacing: 8
    }
}
