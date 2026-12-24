import QtQuick
import qs.common

Rectangle {
    id: root
    property string icon
    property int iconSize: 18
    property string text
    property bool bold: false
    property bool active: false
    signal clicked
    signal middleClicked
    signal scrolled(real steps)

    width: content.width + 18
    height: 28
    radius: 8
    color: active ? Theme.hover : mouse.containsMouse ? Theme.raised : "transparent"

    Row {
        id: content
        anchors.centerIn: parent
        spacing: 6

        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.icon !== ""
            name: root.icon
            size: root.iconSize
        }

        Label {
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: root.text
            font.bold: root.bold
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        onClicked: event => event.button === Qt.MiddleButton ? root.middleClicked() : root.clicked()
        onWheel: event => root.scrolled(event.angleDelta.y / 120)
    }
}
