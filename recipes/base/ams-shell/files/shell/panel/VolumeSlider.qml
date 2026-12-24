import QtQuick
import qs.common

Item {
    id: root
    property real value
    property bool dimmed: false
    signal moved(real value)
    signal scrolled(real steps)

    width: parent?.width ?? 0
    height: 24

    Rectangle {
        id: track
        anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
        height: 6
        radius: 3
        color: Theme.raised

        Rectangle {
            width: parent.width * Math.min(1, root.value)
            height: parent.height
            radius: 3
            color: root.dimmed ? Theme.muted : Theme.accent
        }
    }

    Rectangle {
        x: (root.width - width) * Math.min(1, root.value)
        anchors.verticalCenter: parent.verticalCenter
        width: 16
        height: 16
        radius: 8
        color: Theme.text
    }

    MouseArea {
        anchors.fill: parent
        onPositionChanged: event => root.moved(event.x / width)
        onPressed: event => root.moved(event.x / width)
        onWheel: event => root.scrolled(event.angleDelta.y / 120)
    }
}
