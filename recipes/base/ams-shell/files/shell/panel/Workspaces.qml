import QtQuick
import qs.common

// Рабочие пространства одного экрана. Щелчок открывает, колесо переходит к соседнему.
Item {
    id: root
    required property string output
    // Ряд шире этого прокручивается сам, видимое пространство остаётся на виду.
    property int limit: 400
    readonly property var list: Niri.workspacesOn(output)
    readonly property int current: list.findIndex(workspace => workspace.is_active)
    property real turned: 0

    width: Math.min(row.width, limit)
    height: 28
    clip: true

    Row {
        id: row
        readonly property var shown: buttons.count > root.current && root.current >= 0 ? buttons.itemAt(root.current) : null
        x: shown ? Math.max(root.width - width, Math.min(0, root.width / 2 - shown.x - shown.width / 2)) : 0
        spacing: 4

        Repeater {
            id: buttons
            model: root.list

            Rectangle {
                id: button
                required property var modelData
                readonly property bool urgent: modelData.is_urgent && !modelData.is_active
                width: Math.max(28, Math.min(140, label.implicitWidth + 18))
                height: 28
                radius: 8
                color: urgent ? Theme.warm : modelData.is_active ? Theme.hover : mouse.containsMouse ? Theme.raised : "transparent"

                Label {
                    id: label
                    anchors.centerIn: parent
                    width: Math.min(implicitWidth, 122)
                    text: button.modelData.name ?? button.modelData.idx
                    font.bold: button.modelData.is_active
                    // Последнее пространство всегда пустое, оно приглушено.
                    color: button.urgent ? Theme.night : button.modelData.is_active ? Theme.accent : button.modelData.active_window_id === null ? Theme.muted : Theme.text
                }

                MouseArea {
                    id: mouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: Niri.focusWorkspace(button.modelData.id)
                }
            }
        }
    }

    // Тачпад присылает доли шага, они копятся до целого.
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            root.turned -= event.angleDelta.y / 120;
            const steps = Math.trunc(root.turned);
            if (steps === 0)
                return;
            root.turned -= steps;
            const target = root.list[Math.max(0, Math.min(root.list.length - 1, root.current + steps))];
            if (target && !target.is_active)
                Niri.focusWorkspace(target.id);
        }
    }
}
