import QtQuick
import Quickshell.Io
import qs.common

// Маленький месяц под часами: листают стрелки, клавиши влево и вправо и колесо мыши.
// События меняет программа ams-calendar, здесь они только видны.
Flyout {
    id: root
    centered: true
    cardWidth: 340
    onVisibleChanged: {
        program.reload();
        Calendar.show(0);
        month.forceActiveFocus();
    }

    function openCalendar() {
        Niri.openProgram("ams-calendar", Events.key(Calendar.selected));
        Flyouts.close();
    }

    // Программу могли удалить в «Магазине».
    FileView {
        id: program
        property bool installed: true
        path: "/usr/share/applications/ams-calendar.desktop"
        printErrors: false
        onLoaded: installed = true
        onLoadFailed: installed = false
    }

    Item {
        id: month
        width: parent.width
        height: body.height
        focus: true
        Keys.onReturnPressed: root.openCalendar()
        Keys.onEnterPressed: root.openCalendar()
        Keys.onLeftPressed: Calendar.show(Calendar.shift - 1)
        Keys.onRightPressed: Calendar.show(Calendar.shift + 1)

        WheelHandler {
            // Тачпад присылает много мелких шагов, месяц меняет только полный.
            property real steps: 0
            onWheel: event => {
                steps += event.angleDelta.y / 120;
                const whole = Math.trunc(steps);
                steps -= whole;
                if (whole)
                    Calendar.show(Calendar.shift - whole);
            }
        }

        Column {
            id: body
            width: parent.width
            spacing: 8

            Item {
                width: parent.width
                height: 28

                PanelButton {
                    anchors.left: parent.left
                    icon: "previous"
                    onClicked: Calendar.show(Calendar.shift - 1)
                }

                // Щелчок по названию возвращает текущий месяц.
                PanelButton {
                    anchors.centerIn: parent
                    text: Calendar.title
                    bold: true
                    onClicked: Calendar.show(0)
                }

                PanelButton {
                    anchors.right: parent.right
                    icon: "next"
                    onClicked: Calendar.show(Calendar.shift + 1)
                }
            }

            Grid {
                id: grid
                readonly property int cell: Math.floor(parent.width / 7)
                anchors.horizontalCenter: parent.horizontalCenter
                columns: 7

                Repeater {
                    model: ["пн", "вт", "ср", "чт", "пт", "сб", "вс"]

                    Label {
                        required property string modelData
                        width: grid.cell
                        height: 26
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        text: modelData
                        color: Theme.muted
                        font.pixelSize: Theme.smallSize
                    }
                }

                Repeater {
                    model: Calendar.days

                    Item {
                        id: day
                        required property date modelData
                        readonly property bool today: Calendar.same(modelData, Time.now)
                        readonly property bool selected: Calendar.same(modelData, Calendar.selected)
                        width: grid.cell
                        height: 34

                        Rectangle {
                            anchors.centerIn: parent
                            width: 30
                            height: 30
                            radius: 15
                            color: day.today ? Theme.accent : mouse.containsMouse ? Theme.hover : "transparent"
                            border.width: day.selected ? 2 : 0
                            border.color: day.today ? Theme.text : Theme.accent
                        }

                        // Точка под числом: в этот день что-то есть.
                        Rectangle {
                            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 4 }
                            width: 4
                            height: 4
                            radius: 2
                            visible: Events.on(day.modelData).length > 0
                            color: day.today ? Theme.night : Theme.accent
                        }

                        MouseArea {
                            id: mouse
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: {
                                Calendar.pick(day.modelData);
                                month.forceActiveFocus();
                            }
                        }

                        Label {
                            anchors.centerIn: parent
                            text: day.modelData.getDate()
                            font.bold: day.today
                            // Дни соседних месяцев бледнее.
                            opacity: day.modelData.getMonth() === Calendar.first.getMonth() ? 1 : 0.35
                            color: day.today ? Theme.night : day.modelData.getDay() % 6 === 0 ? Theme.warm : Theme.text
                        }
                    }
                }
            }
        }
    }

    Label {
        text: Time.locale.toString(Calendar.selected, "d MMMM, dddd")
        color: Theme.muted
    }

    ListView {
        width: parent.width
        height: Math.min(contentHeight, 5 * 36)
        visible: count > 0
        clip: true
        model: Events.on(Calendar.selected)

        delegate: ListRow {
            required property var modelData
            width: ListView.view.width
            icon: modelData.remind >= 0 ? "bell" : ""
            text: (modelData.time ? modelData.time + "  " : "") + modelData.title
        }
    }

    Label {
        visible: text !== ""
        width: parent.width
        wrapMode: Text.Wrap
        text: Events.error
        color: Theme.danger
    }

    ListRow {
        text: program.installed ? "Открыть календарь" : "Установить календарь"
        icon: "next"
        onClicked: root.openCalendar()
    }
}
