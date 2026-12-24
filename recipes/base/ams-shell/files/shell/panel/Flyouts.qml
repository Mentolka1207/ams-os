pragma Singleton
import QtQuick
import Quickshell

// Открыто не больше одного окна, и только на одном экране.
Singleton {
    property string name: ""
    property var screen: null

    function toggle(which, where) {
        const target = where ?? Quickshell.screens[0];
        name = name === which && screen === target ? "" : which;
        screen = target;
    }

    function close() {
        name = "";
    }
}
