import QtQuick
import qs.common

Column {
    spacing: 2

    Label {
        anchors.horizontalCenter: parent.horizontalCenter
        text: Time.time
        font { pixelSize: 96; weight: Font.Light }
    }

    Label {
        anchors.horizontalCenter: parent.horizontalCenter
        text: Time.longDate
        font.pixelSize: 20
        color: Theme.muted
    }
}
