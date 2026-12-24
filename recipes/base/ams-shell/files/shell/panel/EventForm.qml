import QtQuick
import qs.common

// Новое событие для выбранного дня: время, название и напоминание.
Column {
    id: root
    property string error: ""
    property int choice: 2
    property alias first: time.field
    readonly property var reminders: [
        { minutes: -1, text: "нет" },
        { minutes: 0, text: "в начале" },
        { minutes: 10, text: "за 10 минут" },
        { minutes: 60, text: "за час" },
        { minutes: 1440, text: "за день" }
    ]

    function reset() {
        time.text = title.text = error = "";
        choice = 2;
    }

    function submit() {
        const parsed = Events.parseTime(time.text);
        error = parsed === null ? "Время пишут так: 15:30" : !title.text.trim() ? "Напиши название события" : "";
        // Если файл событий не читается, набранное остаётся в полях.
        if (error || !Events.ready)
            return;
        Events.add(Calendar.selected, parsed, title.text.trim(), reminders[choice].minutes);
        reset();
        time.forceActiveFocus();
    }

    spacing: 6

    component Field: Rectangle {
        property alias text: input.text
        property alias hint: placeholder.text
        property alias field: input
        height: 34
        radius: 8
        color: Theme.raised
        border.color: input.activeFocus ? Theme.accent : Theme.line

        TextInput {
            id: input
            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
            verticalAlignment: TextInput.AlignVCenter
            color: Theme.text
            selectionColor: Theme.accent
            clip: true
            maximumLength: 200
            font { family: Theme.font; pixelSize: Theme.textSize }
            onTextEdited: root.error = ""
            onAccepted: root.submit()

            Label {
                id: placeholder
                anchors.verticalCenter: parent.verticalCenter
                visible: !input.text
                color: Theme.muted
            }
        }

        function forceActiveFocus() {
            input.forceActiveFocus();
        }
    }

    Row {
        width: parent.width
        spacing: 6

        Field {
            id: time
            width: 64
            hint: "Время"
            field.KeyNavigation.tab: title.field
        }

        Field {
            id: title
            width: parent.width - time.width - add.width - 12
            hint: "Новое событие"
            field.KeyNavigation.tab: time.field
        }

        PanelButton {
            id: add
            anchors.verticalCenter: parent.verticalCenter
            icon: "plus"
            onClicked: root.submit()
        }
    }

    // Щелчок перебирает варианты.
    ListRow {
        icon: "bell"
        text: "Напомнить"
        note: root.reminders[root.choice].text
        onClicked: root.choice = (root.choice + 1) % root.reminders.length
    }

    Label {
        visible: text !== ""
        width: parent.width
        wrapMode: Text.Wrap
        text: root.error || Events.error
        color: Theme.danger
    }
}
