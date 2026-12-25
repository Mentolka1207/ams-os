pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Services.SystemTray

// Значки программ. Служба трея в сеансе одна, её держит Quickshell.
Singleton {
    id: root
    readonly property var items: SystemTray.items.values
    // Чьё меню открыто, над какой точкой экрана, и путь в нём: само меню, потом вложенные.
    property var item: null
    property real at: 0
    property var path: []

    function showMenu(which, screen, x) {
        item = which;
        at = x;
        path = [which.menu];
        if (Flyouts.name !== "tray" || Flyouts.screen !== screen)
            Flyouts.toggle("tray", screen);
    }

    // Программа закрылась вместе со своим меню.
    onItemsChanged: if (item && !items.includes(item)) forget()

    Connections {
        target: Flyouts
        function onNameChanged() {
            if (Flyouts.name !== "tray")
                root.forget();
        }
    }

    function forget() {
        path = [];
        item = null;
        if (Flyouts.name === "tray")
            Flyouts.close();
    }
}
