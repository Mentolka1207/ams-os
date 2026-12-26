import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.common

// Окно под панелью: справа, посередине или под точкой at. Закрывается по Esc и по щелчку мимо.
PanelWindow {
    id: root
    default property alias content: column.data
    required property string name
    // Сравнивать с самим screen нельзя: он меняется вместе с visible, и привязка зацикливается.
    required property ShellScreen monitor
    property int cardWidth: 340
    property bool centered: false
    property real at: -1

    screen: monitor
    visible: Flyouts.name === name && Flyouts.screen === monitor
    anchors { left: true; right: true; top: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.namespace: "ams-flyout"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    // Слой во весь экран, размывается только место под карточкой.
    BackgroundEffect.blurRegion: Theme.glass ? area : null

    Region {
        id: area
        item: card
        radius: Theme.radius
    }

    MouseArea {
        anchors.fill: parent
        onClicked: Flyouts.close()
    }

    Rectangle {
        id: card
        x: root.at >= 0 ? Math.max(8, Math.min(parent.width - width - 8, Math.round(root.at - width / 2)))
            : root.centered ? Math.round((parent.width - width) / 2) : parent.width - width - 8
        y: Theme.panelHeight + 8
        width: root.cardWidth
        height: column.implicitHeight + 32
        radius: Theme.radius
        color: Theme.sheet
        border.color: Theme.edge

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
