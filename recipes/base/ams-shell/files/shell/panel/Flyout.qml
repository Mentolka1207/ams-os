import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.common

// Окно под панелью, справа или посередине. Закрывается по Esc и по щелчку мимо.
PanelWindow {
    id: root
    default property alias content: column.data
    required property string name
    // Сравнивать с самим screen нельзя: он меняется вместе с visible, и привязка зацикливается.
    required property ShellScreen monitor
    property int cardWidth: 340
    property bool centered: false

    screen: monitor
    visible: Flyouts.name === name && Flyouts.screen === monitor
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
        x: root.centered ? Math.round((parent.width - width) / 2) : parent.width - width - 8
        y: Theme.panelHeight + 8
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
