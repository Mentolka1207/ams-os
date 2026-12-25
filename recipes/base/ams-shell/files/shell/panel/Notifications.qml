import QtQuick
import Quickshell
import Quickshell.Services.Notifications
import Quickshell.Wayland
import qs.common

// Служба org.freedesktop.Notifications и карточки под панелью справа.
Scope {
    // Новое предупреждение о батарее заменяет старое, а с зарядкой пропадает и оно.
    function dropBattery() {
        server.trackedNotifications.values.filter(notification => notification.appName === "Батарея").forEach(notification => notification.dismiss());
    }

    Connections {
        target: Battery
        function onDangerChanged() {
            if (!Battery.danger)
                dropBattery();
        }
    }

    NotificationServer {
        id: server
        bodySupported: true
        actionsSupported: true
        imageSupported: true
        onNotification: notification => {
            if (notification.appName === "Батарея")
                dropBattery();
            notification.tracked = true;
            History.add(notification);
        }
    }

    PanelWindow {
        // Открытая история показывает те же уведомления, карточки ждут, пока её закроют.
        visible: server.trackedNotifications.values.length > 0 && !History.open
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
