import QtQuick
import qs.common

Flyout {
    Label {
        text: "Яркость экрана"
        font { pixelSize: 15; bold: true }
    }

    Label {
        visible: !Backlight.available
        text: "У этого экрана яркость не меняется"
        color: Theme.muted
    }

    Row {
        visible: Backlight.available
        width: parent.width
        spacing: 10

        Icon {
            id: sun
            anchors.verticalCenter: parent.verticalCenter
            name: "brightness"
        }

        VolumeSlider {
            width: parent.width - sun.width - percent.width - 20
            anchors.verticalCenter: parent.verticalCenter
            value: Backlight.percent / 100
            onMoved: value => Backlight.set(value * 100)
            onScrolled: steps => Backlight.step(steps * 5)
        }

        Label {
            id: percent
            width: 42
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: Backlight.percent + "%"
        }
    }
}
