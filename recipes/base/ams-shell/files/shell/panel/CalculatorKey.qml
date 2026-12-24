import QtQuick
import qs.common

Rectangle {
    id: root
    property string text
    property bool quiet: false
    property bool main: false

    radius: 8
    color: main ? (mouse.containsMouse ? Theme.text : Theme.accent) : mouse.containsMouse ? Theme.hover : quiet ? Theme.raised : Theme.line

    Label {
        anchors.centerIn: parent
        text: root.text
        color: root.main ? Theme.night : Theme.text
        font.pixelSize: 18
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        onClicked: Calculator.press(root.text)
    }
}
