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
        // На узком экране часы сдвигаются влево, чтобы кнопки их не закрывали.
        x: Math.max(8, Math.min(Math.round((parent.width - width) / 2), buttons.x - width - 8))
        anchors.verticalCenter: parent.verticalCenter
        text: Time.shortDate + "   " + Time.time
        bold: true
        active: calendar.visible
        onClicked: Flyouts.toggle("calendar", root.screen)
    }

    Row {
        id: buttons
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
            visible: Bluetooth.adapter !== null
            icon: Bluetooth.icon
            active: bluetooth.visible
            onClicked: Flyouts.toggle("bluetooth", root.screen)
        }

        PanelButton {
            icon: Network.icon
            active: network.visible
            onClicked: Flyouts.toggle("network", root.screen)
        }

        PanelButton {
            visible: Backlight.available
            icon: "brightness"
            text: Backlight.percent + "%"
            active: backlight.visible
            onClicked: Flyouts.toggle("backlight", root.screen)
            onScrolled: steps => Backlight.set(Backlight.percent + steps * 5)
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
            visible: Battery.available
            icon: Battery.icon
            text: Battery.percent + "%"
            active: battery.visible
            onClicked: Flyouts.toggle("battery", root.screen)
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
        monitor: root.screen
    }

    BluetoothFlyout {
        id: bluetooth
        name: "bluetooth"
        monitor: root.screen
    }

    BacklightFlyout {
        id: backlight
        name: "backlight"
        monitor: root.screen
    }

    BatteryFlyout {
        id: battery
        name: "battery"
        monitor: root.screen
    }

    AudioFlyout {
        id: audio
        name: "audio"
        monitor: root.screen
    }

    CalendarFlyout {
        id: calendar
        name: "calendar"
        monitor: root.screen
    }

    PowerFlyout {
        id: power
        name: "power"
        monitor: root.screen
    }
}
