import QtQuick
import qs.common

// Значки, которым не хватило места на панели.
Flyout {
    id: root
    required property int places
    readonly property var rest: Tray.items.slice(places)
    cardWidth: 6 * 28 + 5 * 4 + 32
    onRestChanged: if (visible && rest.length === 0) Flyouts.close()

    Flow {
        width: parent.width
        spacing: 4

        Repeater {
            model: root.rest

            TrayIcon {
                screen: root.monitor
            }
        }
    }
}
