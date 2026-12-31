import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.common

PanelWindow {
    id: root
    anchors { left: true; right: true; top: true }
    implicitHeight: Theme.panelHeight
    readonly property int trayPlaces: width < 1000 ? 3 : 6
    color: Theme.bar
    WlrLayershell.namespace: "ams-panel"
    BackgroundEffect.blurRegion: Theme.glass ? area : null

    Region {
        id: area
        item: root.contentItem
    }

    Workspaces {
        id: workspaces
        anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
        output: root.screen?.name ?? ""
        limit: Math.round(root.width * 0.3)
    }

    PanelButton {
        // На узком экране часы сдвигаются влево, чтобы кнопки их не закрывали, но не дальше пространств. Совсем мало места: остаётся время.
        readonly property real start: workspaces.x + workspaces.width + 8
        x: Math.max(start, Math.min(Math.round((parent.width - width) / 2), buttons.x - width - 8))
        anchors.verticalCenter: parent.verticalCenter
        text: date.width + 34 > buttons.x - start ? Time.time : date.text
        bold: true
        active: calendar.visible
        onClicked: Flyouts.toggle("calendar", root.screen)
    }

    TextMetrics {
        id: date
        font { family: Theme.font; pixelSize: Theme.textSize; bold: true }
        text: Time.shortDate + "   " + Time.time
    }

    Row {
        id: buttons
        anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        spacing: 4

        Repeater {
            model: Tray.items.slice(0, root.trayPlaces)

            TrayIcon {
                screen: root.screen
            }
        }

        PanelButton {
            id: more
            visible: Tray.items.length > root.trayPlaces
            icon: "more"
            active: trayMore.visible
            onClicked: Flyouts.toggle("trayMore", root.screen)
        }

        PanelButton {
            visible: Update.kind !== ""
            icon: "update"
            active: update.visible
            onClicked: Flyouts.toggle("update", root.screen)
        }

        PanelButton {
            icon: "bell"
            text: History.unread || ""
            active: notifications.visible
            onClicked: Flyouts.toggle("notifications", root.screen)
        }

        LayoutBadge {
            anchors.verticalCenter: parent.verticalCenter
        }

        PanelButton {
            icon: "calculator"
            active: Niri.calculator !== null
            onClicked: Niri.toggleCalculator()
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
            onScrolled: steps => Backlight.step(steps * 5)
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

    TrayFlyout {
        name: "tray"
        monitor: root.screen
    }

    TrayMoreFlyout {
        id: trayMore
        name: "trayMore"
        monitor: root.screen
        places: root.trayPlaces
        at: buttons.x + more.x + more.width / 2
    }

    NotificationsFlyout {
        id: notifications
        name: "notifications"
        monitor: root.screen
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

    UpdateFlyout {
        id: update
        name: "update"
        monitor: root.screen
    }

    PowerFlyout {
        id: power
        name: "power"
        monitor: root.screen
    }
}
