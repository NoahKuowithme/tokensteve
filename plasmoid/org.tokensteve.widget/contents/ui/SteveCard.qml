// Liquid Glass card: translucent gradient, specular top edge, soft border.
import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Rectangle {
    id: card
    default property alias content: inner.data
    property alias spacing: inner.spacing

    Layout.fillWidth: true
    radius: 20
    gradient: Gradient {
        GradientStop { position: 0.0; color: Qt.rgba(0.55, 0.65, 0.95, 0.16) }
        GradientStop { position: 0.5; color: Qt.rgba(0.35, 0.45, 0.80, 0.10) }
        GradientStop { position: 1.0; color: Qt.rgba(0.20, 0.28, 0.55, 0.14) }
    }
    border.width: 1
    border.color: Qt.rgba(1, 1, 1, 0.22)
    implicitHeight: inner.implicitHeight + 32

    // Specular highlight along the top edge
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: 1
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        height: 1
        radius: 1
        color: Qt.rgba(1, 1, 1, 0.45)
    }

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: 16
        spacing: 12
    }
}
