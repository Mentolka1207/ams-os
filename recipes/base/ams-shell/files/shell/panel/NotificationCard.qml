import QtQuick
import Quickshell.Services.Notifications
import qs.common

Rectangle {
    id: root
    required property Notification notification
    readonly property bool critical: notification.urgency === NotificationUrgency.Critical
    // Время в миллисекундах: -1 на усмотрение оболочки, 0 не закрывать. Срочные закрывает только человек.
    readonly property int timeout: critical || notification.expireTimeout === 0 ? 0 : notification.expireTimeout > 0 ? notification.expireTimeout : 6000

    width: parent?.width ?? 0
    height: content.implicitHeight + 28
    radius: Theme.radius
    color: Theme.night
    border.color: critical ? Theme.warm : Theme.line

    Timer {
        interval: Math.max(1000, root.timeout)
        running: root.timeout > 0 && !hover.hovered && !History.open
        onTriggered: root.notification.expire()
    }

    HoverHandler {
        id: hover
    }

    MouseArea {
        anchors.fill: parent
        onClicked: {
            const action = root.notification.actions.find(a => a.identifier === "default");
            if (action)
                action.invoke();
            else
                root.notification.dismiss();
        }
    }

    Column {
        id: content
        anchors { left: parent.left; right: picture.visible ? picture.left : close.left; top: parent.top; margins: 14 }
        spacing: 4

        Label {
            width: parent.width
            visible: text !== ""
            text: root.notification.appName
            color: Theme.muted
            font.pixelSize: Theme.smallSize
        }

        Label {
            width: parent.width
            text: root.notification.summary
            wrapMode: Text.Wrap
            maximumLineCount: 2
            font.bold: true
        }

        Label {
            width: parent.width
            visible: text !== ""
            text: root.notification.body
            wrapMode: Text.Wrap
            maximumLineCount: 6
        }

        Flow {
            width: parent.width
            topPadding: 6
            spacing: 8
            visible: actions.count > 0

            Repeater {
                id: actions
                model: root.notification.actions.filter(a => a.identifier !== "default")

                Rectangle {
                    required property NotificationAction modelData
                    width: title.implicitWidth + 24
                    height: 28
                    radius: 8
                    color: press.containsMouse ? Theme.hover : Theme.raised

                    Label {
                        id: title
                        anchors.centerIn: parent
                        text: parent.modelData.text
                    }

                    MouseArea {
                        id: press
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: parent.modelData.invoke()
                    }
                }
            }
        }
    }

    Image {
        id: picture
        anchors { right: close.left; top: parent.top; margins: 14 }
        width: 48
        height: 48
        visible: status === Image.Ready
        source: root.notification.image
        fillMode: Image.PreserveAspectFit
    }

    Rectangle {
        id: close
        anchors { right: parent.right; top: parent.top; margins: 8 }
        width: 24
        height: 24
        radius: 12
        color: closeMouse.containsMouse ? Theme.hover : "transparent"

        Icon {
            anchors.centerIn: parent
            name: "close"
            size: 12
        }

        MouseArea {
            id: closeMouse
            anchors.fill: parent
            hoverEnabled: true
            onClicked: root.notification.dismiss()
        }
    }
}
