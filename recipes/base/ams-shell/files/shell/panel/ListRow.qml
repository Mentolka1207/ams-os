import QtQuick
import qs.common

Rectangle {
    id: root
    property string icon
    property string text
    property string note
    property bool active: false
    property bool removable: false
    signal clicked
    signal removed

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
        anchors { right: parent.right; rightMargin: root.removable ? 36 : 10; verticalCenter: parent.verticalCenter }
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

    Rectangle {
        visible: root.removable
        anchors { right: parent.right; rightMargin: 6; verticalCenter: parent.verticalCenter }
        width: 24
        height: 24
        radius: 12
        color: removeMouse.containsMouse ? Theme.line : "transparent"

        Icon {
            anchors.centerIn: parent
            name: "close"
            size: 12
        }

        MouseArea {
            id: removeMouse
            anchors.fill: parent
            hoverEnabled: true
            onClicked: root.removed()
        }
    }
}
