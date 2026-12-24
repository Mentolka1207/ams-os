import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.common

PanelWindow {
    id: root
    anchors { left: true; right: true; top: true }
    implicitHeight: Theme.panelHeight
    color: Theme.surface
    WlrLayershell.namespace: "ams-panel"

    Label {
        anchors.centerIn: parent
        text: Time.shortDate + "   " + Time.time
        font.bold: true
    }

    Row {
        anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        spacing: 4

        LayoutBadge {
            anchors.verticalCenter: parent.verticalCenter
        }

        PanelButton {
            icon: Network.icon
            active: network.visible
            onClicked: Flyouts.toggle("network", root.screen)
        }

        PanelButton {
            icon: Audio.icon
            text: Audio.available ? Audio.percent + "%" : ""
            active: audio.visible
            onClicked: Flyouts.toggle("audio", root.screen)
            onScrolled: steps => Audio.change(steps * 0.05)
            onMiddleClicked: Audio.toggleMute()
        }
    }

    NetworkFlyout {
        id: network
        name: "network"
        screen: root.screen
    }

    AudioFlyout {
        id: audio
        name: "audio"
        screen: root.screen
    }
}
