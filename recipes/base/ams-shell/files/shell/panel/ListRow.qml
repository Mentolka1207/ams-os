import QtQuick
import qs.common

Rectangle {
    id: root
    property string icon
    property string text
    property string note
    property bool active: false
    signal clicked

    width: parent?.width ?? 0
    height: 36
    radius: 8
    color: mouse.containsMouse ? Theme.hover : active ? Theme.raised : "transparent"

    Icon {
        id: picture
        anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
        visible: root.icon !== ""
        name: root.icon
    }

    Label {
        anchors {
            left: picture.visible ? picture.right : parent.left
            right: note.left
            leftMargin: 10
            rightMargin: 8
            verticalCenter: parent.verticalCenter
        }
        text: root.text
    }

    Label {
        id: note
        anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
        text: root.note
        color: root.active ? Theme.accent : Theme.muted
        font.pixelSize: Theme.smallSize
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        onClicked: root.clicked()
    }
}
