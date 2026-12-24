import QtQuick
import qs.common

// Имя, поле пароля и раскладка. Общая часть экрана входа и блокировки.
Column {
    id: root
    property string user
    property string error
    property bool busy: false
    signal submitted(string password)
    signal edited

    // После ошибки пароль вводят заново.
    function reset() {
        input.clear();
        input.forceActiveFocus();
    }

    width: 320
    spacing: 14

    Label {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: root.user
        font.pixelSize: 20
    }

    Rectangle {
        id: field
        width: parent.width
        height: 46
        radius: Theme.radius
        color: Theme.surface
        border.width: 2
        border.color: root.error ? Theme.danger : input.activeFocus ? Theme.accent : Theme.line

        TextInput {
            id: input
            anchors { left: parent.left; right: layout.left; leftMargin: 16; rightMargin: 10; verticalCenter: parent.verticalCenter }
            focus: true
            enabled: !root.busy
            echoMode: TextInput.Password
            passwordCharacter: "•"
            inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            color: Theme.text
            font { family: Theme.font; pixelSize: 16 }
            selectionColor: Theme.accent
            clip: true
            // Поле на время проверки выключается и теряет фокус, возвращаем его.
            onEnabledChanged: if (enabled) forceActiveFocus()
            onTextEdited: root.edited()
            onAccepted: if (text) root.submitted(text)

            Label {
                anchors.verticalCenter: parent.verticalCenter
                visible: !input.text
                text: root.busy ? "Проверяю…" : "Пароль"
                color: Theme.muted
                font.pixelSize: 15
            }
        }

        LayoutBadge {
            id: layout
            anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
        }
    }

    Label {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: root.error || " "
        color: Theme.danger
    }

    Component.onCompleted: input.forceActiveFocus()
}
