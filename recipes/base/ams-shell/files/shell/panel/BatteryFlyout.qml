import QtQuick
import qs.common

Flyout {
    cardWidth: 300

    Label {
        text: "Батарея"
        font { pixelSize: 15; bold: true }
    }

    Label {
        visible: !Battery.available
        text: "Батареи нет"
        color: Theme.muted
    }

    Column {
        visible: Battery.available
        width: parent.width
        spacing: 8

        Row {
            spacing: 10

            Icon {
                anchors.verticalCenter: parent.verticalCenter
                name: Battery.icon
                size: 32
            }

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: Battery.percent + "%"
                font.pixelSize: 26
            }
        }

        Label {
            width: parent.width
            text: Battery.status
        }

        Label {
            width: parent.width
            visible: text !== ""
            text: Battery.estimate
            color: Theme.muted
        }
    }
}
