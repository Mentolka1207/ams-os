import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.common

// Окно под панелью справа. Закрывается по Esc и по щелчку мимо.
PanelWindow {
    id: root
    default property alias content: column.data
    required property string name
    property int cardWidth: 340

    visible: Flyouts.name === name && Flyouts.screen === screen
    anchors { left: true; right: true; top: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.namespace: "ams-flyout"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    MouseArea {
        anchors.fill: parent
        onClicked: Flyouts.close()
    }

    Rectangle {
        anchors { top: parent.top; right: parent.right; topMargin: Theme.panelHeight + 8; rightMargin: 8 }
        width: root.cardWidth
        height: column.implicitHeight + 32
        radius: Theme.radius
        color: Theme.night
        border.color: Theme.line

        // Щелчок по самому окну его не закрывает.
        MouseArea {
            anchors.fill: parent
        }

        FocusScope {
            anchors { fill: parent; margins: 16 }
            focus: true
            Keys.onEscapePressed: Flyouts.close()

            Column {
                id: column
                width: parent.width
                spacing: 10
            }
        }
    }
}
