import QtQuick
import Quickshell
import Quickshell.Services.Notifications
import Quickshell.Wayland
import qs.common

// Служба org.freedesktop.Notifications и карточки под панелью справа.
Scope {
    NotificationServer {
        id: server
        bodySupported: true
        actionsSupported: true
        imageSupported: true
        onNotification: notification => notification.tracked = true
    }

    PanelWindow {
        visible: server.trackedNotifications.values.length > 0
        anchors { top: true; right: true }
        margins { top: 8; right: 8 }
        implicitWidth: 360
        implicitHeight: Math.max(1, column.implicitHeight)
        color: "transparent"
        WlrLayershell.namespace: "ams-notifications"
        WlrLayershell.layer: WlrLayer.Overlay

        Column {
            id: column
            width: parent.width
            spacing: 8

            Repeater {
                // Новые сверху. Больше пяти сразу не показываем, остальные появятся, когда закроются эти.
                model: [...server.trackedNotifications.values].reverse().slice(0, 5)

                NotificationCard {
                    required property Notification modelData
                    notification: modelData
                }
            }
        }
    }
}
