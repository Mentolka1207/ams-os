import QtQuick
import Quickshell
import qs.common

Item {
    id: root
    required property var modelData
    width: parent?.width ?? 0
    height: modelData.isSeparator ? 9 : 32

    Rectangle {
        anchors.centerIn: parent
        visible: root.modelData.isSeparator
        width: parent.width
        height: 1
        color: Theme.line
    }

    Rectangle {
        anchors.fill: parent
        visible: !root.modelData.isSeparator
        opacity: root.modelData.enabled ? 1 : 0.45
        radius: 8
        color: mouse.containsMouse ? Theme.hover : "transparent"

        Icon {
            id: mark
            anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
            size: 16
            visible: root.modelData.checkState === Qt.Checked && root.modelData.buttonType !== QsMenuButtonType.None
            name: root.modelData.buttonType === QsMenuButtonType.RadioButton ? "dot" : "check"
        }

        Image {
            anchors.fill: mark
            visible: !mark.visible && status === Image.Ready
            source: root.modelData.icon
            sourceSize: Qt.size(32, 32)
            fillMode: Image.PreserveAspectFit
        }

        Label {
            anchors { left: mark.right; right: arrow.left; leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
            text: root.modelData.text
        }

        Icon {
            id: arrow
            anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
            size: 14
            visible: root.modelData.hasChildren
            name: "next"
        }

        MouseArea {
            id: mouse
            anchors.fill: parent
            enabled: root.modelData.enabled && !root.modelData.isSeparator
            hoverEnabled: true
            onClicked: {
                if (root.modelData.hasChildren) {
                    Tray.path = [...Tray.path, root.modelData];
                } else {
                    root.modelData.triggered();
                    Flyouts.close();
                }
            }
        }
    }
}
