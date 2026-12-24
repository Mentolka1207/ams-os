import QtQuick
import qs.common

// Месяц под часами. Листают стрелки, клавиши влево и вправо и колесо мыши.
Flyout {
    id: root
    centered: true
    cardWidth: 340
    onVisibleChanged: Calendar.shift = 0

    Item {
        width: parent.width
        height: body.height
        focus: true
        Keys.onLeftPressed: Calendar.shift--
        Keys.onRightPressed: Calendar.shift++

        WheelHandler {
            // Тачпад присылает много мелких шагов, месяц меняет только полный.
            property real steps: 0
            onWheel: event => {
                steps += event.angleDelta.y / 120;
                const whole = Math.trunc(steps);
                steps -= whole;
                Calendar.shift -= whole;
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
                    onClicked: Calendar.shift--
                }

                // Щелчок по названию возвращает текущий месяц.
                PanelButton {
                    anchors.centerIn: parent
                    text: Calendar.title
                    bold: true
                    onClicked: Calendar.shift = 0
                }

                PanelButton {
                    anchors.right: parent.right
                    icon: "next"
                    onClicked: Calendar.shift++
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
                        readonly property bool today: Calendar.isToday(modelData)
                        width: grid.cell
                        height: 36

                        Rectangle {
                            anchors.centerIn: parent
                            width: 32
                            height: 32
                            radius: 16
                            visible: day.today
                            color: Theme.accent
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
}
