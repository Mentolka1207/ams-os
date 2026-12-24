import QtQuick
import Quickshell
import qs.common

// Обычное окно, а не окно под панелью: калькулятор остаётся на виду, пока работаешь в другой программе.
FloatingWindow {
    id: root
    title: "Калькулятор"
    visible: Calculator.visible
    onClosed: Calculator.visible = false
    implicitWidth: 300
    implicitHeight: 460
    minimumSize: Qt.size(260, 400)
    color: Theme.night

    FocusScope {
        anchors { fill: parent; margins: 12 }
        focus: true

        Keys.onPressed: event => {
            const named = { [Qt.Key_Return]: "=", [Qt.Key_Enter]: "=", [Qt.Key_Backspace]: "⌫", [Qt.Key_Delete]: "C" };
            if (event.key === Qt.Key_Escape)
                Calculator.visible = false;
            else if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
                return;
            else if (named[event.key] || /^[-0-9+*\/().,%=]$/.test(event.text))
                Calculator.press(named[event.key] ?? event.text);
            else
                return;
            event.accepted = true;
        }

        // Свой заголовок вместо стандартного от Qt: тот светлый, а кнопка «свернуть» в niri ничего не делает.
        Item {
            id: header
            width: parent.width
            height: 28

            DragHandler {
                target: null
                onActiveChanged: if (active) root.startSystemMove()
            }

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: root.title
                font { pixelSize: 15; bold: true }
            }

            PanelButton {
                anchors.right: parent.right
                icon: "close"
                iconSize: 12
                onClicked: Calculator.visible = false
            }
        }

        Column {
            id: display
            anchors { top: header.bottom; topMargin: 4 }
            width: parent.width
            spacing: 4

            Label {
                width: parent.width
                height: 18
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideLeft
                text: Calculator.history
                color: Theme.muted
            }

            Label {
                width: parent.width
                height: 44
                horizontalAlignment: Text.AlignRight
                verticalAlignment: Text.AlignVCenter
                // Длинное выражение сначала мельчает, потом теряет начало.
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: 16
                elide: Text.ElideLeft
                text: Calculator.expression || "0"
                font.pixelSize: 32
            }

            Label {
                width: parent.width
                height: 18
                horizontalAlignment: Text.AlignRight
                text: Calculator.error || Calculator.preview
                color: Calculator.error ? Theme.danger : Theme.muted
            }
        }

        Grid {
            id: keys
            readonly property real cellWidth: (width - 3 * spacing) / 4
            readonly property real cellHeight: (parent.height - y - 5 * spacing) / 6
            anchors { top: display.bottom; topMargin: 12 }
            width: parent.width
            columns: 4
            spacing: 6

            Repeater {
                model: ["C", "(", ")", "⌫", "7", "8", "9", "÷", "4", "5", "6", "×", "1", "2", "3", "−", "0", ",", "%", "+"]

                CalculatorKey {
                    required property string modelData
                    width: keys.cellWidth
                    height: keys.cellHeight
                    text: modelData
                    quiet: /\d|,/.test(modelData)
                }
            }
        }

        CalculatorKey {
            anchors.bottom: parent.bottom
            width: parent.width
            height: keys.cellHeight
            text: "="
            main: true
        }
    }
}
