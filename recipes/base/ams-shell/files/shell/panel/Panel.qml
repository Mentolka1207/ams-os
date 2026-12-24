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

    PanelButton {
        anchors.centerIn: parent
        text: Time.shortDate + "   " + Time.time
        bold: true
        active: calendar.visible
        onClicked: Flyouts.toggle("calendar", root.screen)
    }

    Row {
        anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        spacing: 4

        LayoutBadge {
            anchors.verticalCenter: parent.verticalCenter
        }

        PanelButton {
            icon: "calculator"
            active: Calculator.visible
            onClicked: Calculator.visible = !Calculator.visible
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

        PanelButton {
            icon: "power"
            active: power.visible
            onClicked: Flyouts.toggle("power", root.screen)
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

    CalendarFlyout {
        id: calendar
        name: "calendar"
        screen: root.screen
    }

    PowerFlyout {
        id: power
        name: "power"
        screen: root.screen
    }
}
