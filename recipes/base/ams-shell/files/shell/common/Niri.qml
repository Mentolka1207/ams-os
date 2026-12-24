pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Раскладка клавиатуры. niri сам сообщает о каждом переключении, в том числе по Win+Пробел.
Singleton {
    id: root
    property var layouts: []
    property int current: 0
    readonly property string layoutName: layouts[current] ?? ""
    readonly property string layoutCode: code(layoutName)

    // niri отдаёт названия из xkeyboard-config: «English (US)», «Russian».
    function code(name) {
        const known = { English: "EN", Russian: "RU", Ukrainian: "UA", Belarusian: "BY", German: "DE", French: "FR", Spanish: "ES", Polish: "PL", Kazakh: "KZ" };
        const word = name.split(" ")[0];
        return known[word] ?? word.slice(0, 2).toUpperCase();
    }

    function nextLayout() {
        Quickshell.execDetached(["niri", "msg", "action", "switch-layout", "next"]);
    }

    Socket {
        path: Quickshell.env("NIRI_SOCKET")
        connected: true
        onConnectedChanged: {
            if (connected) {
                write('"EventStream"\n');
                flush();
            }
        }
        parser: SplitParser {
            onRead: line => {
                const event = JSON.parse(line);
                if (event.KeyboardLayoutsChanged) {
                    root.layouts = event.KeyboardLayoutsChanged.keyboard_layouts.names;
                    root.current = event.KeyboardLayoutsChanged.keyboard_layouts.current_idx;
                } else if (event.KeyboardLayoutSwitched) {
                    root.current = event.KeyboardLayoutSwitched.idx;
                }
            }
        }
    }
}
