import QtQuick
import Quickshell
import qs.common

// История уведомлений под кнопкой с колокольчиком.
Flyout {
    id: root
    cardWidth: 380
    onVisibleChanged: if (visible) {
        list.positionViewAtBeginning();
        list.forceActiveFocus();
    }

    Item {
        width: parent.width
        height: 28

        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: "Уведомления"
            font { pixelSize: 15; bold: true }
        }

        PanelButton {
            anchors.right: parent.right
            visible: list.count > 0
            text: "Очистить всё"
            onClicked: History.clear()
        }
    }

    Label {
        width: parent.width
        visible: list.count === 0
        text: "Уведомлений нет. История хранится до выхода из сеанса."
        color: Theme.muted
        wrapMode: Text.Wrap
    }

    ListView {
        id: list
        width: parent.width
        height: Math.min(contentHeight, (root.monitor?.height ?? 0) - Theme.panelHeight - 110)
        visible: count > 0
        clip: true
        spacing: 8
        keyNavigationEnabled: false
        boundsBehavior: Flickable.StopAtBounds
        Keys.onUpPressed: contentY = Math.max(0, contentY - 80)
        Keys.onDownPressed: contentY = Math.max(0, Math.min(contentHeight - height, contentY + 80))
        // По ключам список не перематывается к началу, когда приходит новое уведомление.
        model: ScriptModel {
            values: History.entries.map(entry => entry.key)
        }

        delegate: Rectangle {
            id: card
            required property string modelData
            readonly property var entry: History.entries.find(entry => entry.key === modelData) ?? ({})
            readonly property var actions: History.live[modelData]?.actions ?? []
            width: ListView.view.width
            height: content.implicitHeight + 20
            radius: 8
            color: Theme.raised
            border.color: entry.urgent ? Theme.warm : Theme.raised

            Column {
                id: content
                anchors { left: parent.left; right: close.left; top: parent.top; leftMargin: 12; rightMargin: 8; topMargin: 10 }
                spacing: 4

                Label {
                    width: parent.width
                    text: [History.when(card.entry.time ?? 0), card.entry.app].filter(part => part).join("  ")
                    color: Theme.muted
                    font.pixelSize: Theme.smallSize
                }

                Label {
                    width: parent.width
                    text: card.entry.summary ?? ""
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    font.bold: true
                }

                Label {
                    width: parent.width
                    visible: text !== ""
                    text: card.entry.body ?? ""
                    wrapMode: Text.Wrap
                    maximumLineCount: 6
                }

                // Кнопки есть, пока программа ждёт ответа.
                Flow {
                    width: parent.width
                    spacing: 8
                    visible: card.actions.length > 0

                    Repeater {
                        model: card.actions

                        PanelButton {
                            required property var modelData
                            text: modelData.text || "Открыть"
                            active: true
                            onClicked: {
                                Flyouts.close();
                                modelData.invoke();
                            }
                        }
                    }
                }
            }

            PanelButton {
                id: close
                anchors { right: parent.right; top: parent.top; margins: 4 }
                icon: "close"
                iconSize: 12
                onClicked: History.remove(card.modelData)
            }
        }
    }
}
