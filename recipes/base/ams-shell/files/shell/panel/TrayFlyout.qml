import QtQuick
import Quickshell
import qs.common

// Меню программы из трея. Вложенное меню открывается на месте прежнего.
Flyout {
    id: root
    cardWidth: 260
    at: Tray.at

    Label {
        width: parent.width
        text: Tray.item?.title || Tray.item?.id || ""
        color: Theme.muted
        font.pixelSize: Theme.smallSize
    }

    ListRow {
        visible: Tray.path.length > 1
        icon: "previous"
        text: Tray.path[Tray.path.length - 1]?.text ?? ""
        onClicked: Tray.path = Tray.path.slice(0, -1)
    }

    Flickable {
        width: parent.width
        height: Math.min(contentHeight, (root.monitor?.height ?? 0) - Theme.panelHeight - 130)
        contentHeight: levels.height
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
            id: levels
            width: parent.width

            Repeater {
                // Прежние уровни остаются открытыми: программа забыла бы вложенное меню, если закрыть то, из которого оно вышло.
                model: ScriptModel {
                    values: Tray.path
                }

                Column {
                    id: level
                    required property var modelData
                    required property int index
                    width: parent.width
                    visible: index === Tray.path.length - 1

                    QsMenuOpener {
                        id: opener
                        menu: level.modelData
                    }

                    Repeater {
                        model: opener.children

                        TrayMenuItem {}
                    }
                }
            }
        }
    }
}
