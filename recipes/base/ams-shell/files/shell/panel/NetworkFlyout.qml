import QtQuick
import qs.common

Flyout {
    id: root
    onVisibleChanged: {
        if (visible)
            Network.scan();
        else
            Network.cancel();
    }

    Label {
        text: "Сеть"
        font { pixelSize: 15; bold: true }
    }

    Repeater {
        model: Network.wired

        ListRow {
            required property var modelData
            icon: "ethernet"
            text: "Провод, " + modelData.Name
            active: modelData.OperationalState === "routable"
            note: active ? Network.address(modelData) : modelData.OperationalState === "no-carrier" ? "кабель не подключён" : "нет сети"
        }
    }

    Label {
        visible: !Network.wifi
        text: Network.wired.length ? "Адаптера Wi-Fi нет" : "Сетевых устройств нет"
        color: Theme.muted
    }

    Label {
        visible: Network.wifi !== null
        text: Network.wifi?.scanning ? "Wi-Fi, ищу сети…" : "Wi-Fi"
        color: Theme.muted
    }

    ListView {
        width: parent.width
        height: Math.min(contentHeight, 8 * 36)
        clip: true
        model: Network.wifi?.networks ?? []

        delegate: ListRow {
            required property var modelData
            width: ListView.view.width
            icon: Network.signalIcon(modelData.signal)
            text: modelData.ssid
            active: modelData.connected
            note: active ? "отключить" : Network.connecting === modelData.ssid ? "подключаюсь…" : modelData.known ? "сохранена" : modelData.security === "open" ? "без пароля" : ""
            onClicked: active ? Network.disconnect() : Network.connectTo(modelData)
        }
    }

    Column {
        visible: Network.asking !== ""
        width: parent.width
        spacing: 8

        Label {
            width: parent.width
            text: "Пароль для «" + Network.asking + "»"
        }

        Rectangle {
            width: parent.width
            height: 38
            radius: 8
            color: Theme.raised
            border.color: password.activeFocus ? Theme.accent : Theme.line

            TextInput {
                id: password
                anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                verticalAlignment: TextInput.AlignVCenter
                echoMode: TextInput.Password
                color: Theme.text
                clip: true
                font { family: Theme.font; pixelSize: Theme.textSize }
                onVisibleChanged: {
                    clear();
                    if (visible)
                        forceActiveFocus();
                }
                // Пароль WPA не короче 8 знаков.
                onAccepted: if (text.length >= 8) Network.answer(text)
            }
        }

        Label {
            text: "Не меньше 8 знаков, затем Enter"
            color: Theme.muted
            font.pixelSize: Theme.smallSize
        }
    }

    Label {
        visible: Network.error !== ""
        width: parent.width
        wrapMode: Text.Wrap
        text: Network.error
        color: Theme.danger
    }
}
