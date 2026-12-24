import QtQuick

// Раскладка: показывает текущую, щелчок включает следующую.
Rectangle {
    width: 32
    height: 24
    radius: 6
    visible: Niri.layoutCode !== ""
    color: mouse.containsMouse ? Theme.hover : Theme.raised

    Label {
        anchors.centerIn: parent
        text: Niri.layoutCode
        font { pixelSize: 12; bold: true }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        onClicked: Niri.nextLayout()
    }
}
