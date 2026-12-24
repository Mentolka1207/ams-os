import QtQuick
import Quickshell
import qs.common

Flyout {
    id: root
    property string forgetting: ""

    onVisibleChanged: forgetting = ""

    function kind(device) {
        const icon = device.icon;
        return icon.startsWith("audio") ? "звук" : icon === "input-keyboard" ? "клавиатура" : icon === "input-mouse" ? "мышь"
            : icon === "input-gaming" ? "геймпад" : icon === "phone" ? "телефон" : icon === "computer" ? "компьютер" : "";
    }

    function note(device) {
        if (forgetting === device.path)
            return "забыть?";
        if (Bluetooth.busy === device.path)
            return { pair: "сопряжение…", connect: "подключаю…", disconnect: "отключаю…", forget: "забываю…" }[Bluetooth.action];
        if (device.connected)
            return device.battery === null ? "подключено" : "заряд " + device.battery + "%";
        return device.paired ? "не подключено" : kind(device);
    }

    Label {
        text: "Bluetooth"
        font { pixelSize: 15; bold: true }
    }

    Label {
        visible: !Bluetooth.adapter
        text: "Адаптера Bluetooth нет"
        color: Theme.muted
    }

    ListRow {
        visible: Bluetooth.adapter !== null && !Bluetooth.adapter.blocked
        icon: Bluetooth.icon
        text: Bluetooth.adapter?.powered ? "Включён" : "Выключен"
        note: Bluetooth.adapter?.powered ? "выключить" : "включить"
        onClicked: Bluetooth.power(!Bluetooth.adapter.powered)
    }

    Label {
        visible: Bluetooth.adapter?.blocked ?? false
        width: parent.width
        wrapMode: Text.Wrap
        text: "Выключен режимом «в самолёте». Включить его можно клавишей на клавиатуре."
        color: Theme.muted
    }

    ListView {
        visible: count > 0
        width: parent.width
        height: Math.min(contentHeight, 5 * 36)
        clip: true
        // Меняются только те строки, которые изменились: иначе список прыгал бы в начало.
        model: ScriptModel {
            values: Bluetooth.adapter?.powered ? Bluetooth.paired : []
        }

        delegate: ListRow {
            required property var modelData
            width: ListView.view.width
            text: modelData.name
            active: modelData.connected
            note: root.note(modelData)
            removable: true
            onClicked: {
                if (root.forgetting)
                    root.forgetting = "";
                else
                    Bluetooth.run(modelData.connected ? "disconnect" : "connect", modelData);
            }
            // Забытое устройство придётся сопрягать заново, поэтому нужен второй щелчок.
            onRemoved: {
                if (root.forgetting === modelData.path) {
                    root.forgetting = "";
                    Bluetooth.run("forget", modelData);
                } else
                    root.forgetting = modelData.path;
            }
        }
    }

    Label {
        visible: Bluetooth.adapter?.powered ?? false
        text: Bluetooth.nearby.length ? "Рядом" : Bluetooth.adapter?.scanning ? "Ищу устройства рядом…" : "Рядом ничего не найдено"
        color: Theme.muted
    }

    ListView {
        visible: count > 0
        width: parent.width
        height: Math.min(contentHeight, 6 * 36)
        clip: true
        model: ScriptModel {
            values: Bluetooth.adapter?.powered ? Bluetooth.nearby : []
        }

        delegate: ListRow {
            required property var modelData
            width: ListView.view.width
            text: modelData.name
            note: root.note(modelData)
            onClicked: Bluetooth.run("pair", modelData)
        }
    }

    Column {
        id: dialog
        readonly property var question: Bluetooth.question
        readonly property bool typing: question?.kind === "pin" || question?.kind === "passkey"
        visible: question !== null
        width: parent.width
        spacing: 8

        Label {
            width: parent.width
            wrapMode: Text.Wrap
            text: {
                const question = dialog.question;
                if (!question)
                    return "";
                const device = "«" + question.device + "»";
                if (question.type === "show")
                    return "Набери этот код на " + device + " и нажми Enter:";
                if (question.kind === "confirm")
                    return "Такой же код на экране " + device + "?";
                return question.kind === "authorize" ? "Подключить " + device + "?" : "Код для " + device + ", часто это 0000 или 1234";
            }
        }

        Label {
            visible: text !== ""
            text: dialog.question?.code ?? ""
            font { pixelSize: 26; bold: true; letterSpacing: 4 }
        }

        Rectangle {
            visible: dialog.typing
            width: parent.width
            height: 38
            radius: 8
            color: Theme.raised
            border.color: code.activeFocus ? Theme.accent : Theme.line

            TextInput {
                id: code
                anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                verticalAlignment: TextInput.AlignVCenter
                color: Theme.text
                clip: true
                maximumLength: dialog.question?.kind === "passkey" ? 6 : 16
                validator: RegularExpressionValidator {
                    regularExpression: dialog.question?.kind === "passkey" ? /[0-9]*/ : /.*/
                }
                inputMethodHints: dialog.question?.kind === "passkey" ? Qt.ImhDigitsOnly : Qt.ImhNone
                font { family: Theme.font; pixelSize: Theme.textSize }
                onVisibleChanged: {
                    clear();
                    if (visible)
                        forceActiveFocus();
                }
                onAccepted: if (text) Bluetooth.answer(text)
            }
        }

        Row {
            spacing: 8

            PanelButton {
                visible: dialog.question?.type === "ask"
                active: true
                text: dialog.typing ? "Готово" : "Да"
                onClicked: if (!dialog.typing || code.text) Bluetooth.answer(code.text)
            }

            PanelButton {
                text: dialog.question?.type === "ask" && !dialog.typing ? "Нет" : "Отмена"
                onClicked: Bluetooth.cancel()
            }
        }
    }

    Label {
        visible: Bluetooth.error !== "" && !Bluetooth.adapter?.blocked
        width: parent.width
        wrapMode: Text.Wrap
        text: Bluetooth.error
        color: Theme.danger
    }
}
