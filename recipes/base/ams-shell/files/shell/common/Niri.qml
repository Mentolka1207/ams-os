pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Раскладка клавиатуры и рабочие пространства. niri сам сообщает о каждом изменении, как бы его ни сделали.
Singleton {
    id: root
    property var layouts: []
    property int current: 0
    readonly property string layoutName: layouts[current] ?? ""
    readonly property string layoutCode: code(layoutName)
    property var workspaces: []
    // Окно калькулятора, если оно открыто: кнопка на панели его закрывает.
    property var calculator: null

    // niri отдаёт названия из xkeyboard-config: «English (US)», «Russian».
    function code(name) {
        const known = { English: "EN", Russian: "RU", Ukrainian: "UA", Belarusian: "BY", German: "DE", French: "FR", Spanish: "ES", Polish: "PL", Kazakh: "KZ" };
        const word = name.split(" ")[0];
        return known[word] ?? word.slice(0, 2).toUpperCase();
    }

    function nextLayout() {
        Quickshell.execDetached(["niri", "msg", "action", "switch-layout", "next"]);
    }

    function workspacesOn(output) {
        return workspaces.filter(workspace => workspace.output === output).sort((a, b) => a.idx - b.idx);
    }

    // Номер пространства меняется, когда соседнее опустело, поэтому переходим по постоянному id. Команда niri msg его не принимает.
    function focusWorkspace(id) {
        commands.write(JSON.stringify({ Action: { FocusWorkspace: { reference: { Id: id } } } }) + "\n");
        commands.flush();
    }

    // Программу могли удалить в «Магазине», тогда он и откроется на её странице.
    function openProgram(program, argument = "") {
        Quickshell.execDetached(["bash", "-c", 'if command -v "$1" > /dev/null; then exec "$1" ${2:+"$2"}; else exec ams-store "$1"; fi', "bash", program, argument]);
    }

    function toggleCalculator() {
        if (calculator === null)
            openProgram("ams-calculator");
        else
            Quickshell.execDetached(["niri", "msg", "action", "close-window", "--id", String(calculator)]);
    }

    // Соединение, отданное под события, команд больше не принимает.
    Socket {
        id: commands
        path: Quickshell.env("NIRI_SOCKET")
        connected: true
        onConnectedChanged: if (!connected) again.start()
        parser: SplitParser {
            onRead: line => {
                if (JSON.parse(line).Err)
                    console.warn("niri:", line);
            }
        }
    }

    // niri отключает того, кто не успевает читать события.
    Timer {
        id: again
        interval: 1000
        onTriggered: commands.connected = events.connected = true
    }

    Socket {
        id: events
        path: Quickshell.env("NIRI_SOCKET")
        connected: true
        onConnectedChanged: {
            if (connected) {
                write('"EventStream"\n');
                flush();
            } else {
                again.start();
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
                } else if (event.WorkspacesChanged) {
                    root.workspaces = event.WorkspacesChanged.workspaces;
                } else if (event.WorkspaceActivated) {
                    const { id, focused } = event.WorkspaceActivated;
                    const output = root.workspaces.find(workspace => workspace.id === id)?.output;
                    // На каждом экране своё видимое пространство, а выбранное одно на все.
                    root.workspaces = root.workspaces.map(workspace => Object.assign({}, workspace, {
                        is_active: workspace.output === output ? workspace.id === id : workspace.is_active,
                        is_focused: focused ? workspace.id === id : workspace.is_focused
                    }));
                } else if (event.WorkspaceActiveWindowChanged) {
                    const { workspace_id, active_window_id } = event.WorkspaceActiveWindowChanged;
                    root.workspaces = root.workspaces.map(workspace => workspace.id === workspace_id ? Object.assign({}, workspace, { active_window_id }) : workspace);
                } else if (event.WindowsChanged) {
                    root.calculator = event.WindowsChanged.windows.find(window => window.app_id === "ams-calculator")?.id ?? null;
                } else if (event.WindowOpenedOrChanged) {
                    const { id, app_id } = event.WindowOpenedOrChanged.window;
                    if (app_id === "ams-calculator")
                        root.calculator = id;
                } else if (event.WindowClosed) {
                    if (event.WindowClosed.id === root.calculator)
                        root.calculator = null;
                } else if (event.WorkspaceUrgencyChanged) {
                    const { id, urgent } = event.WorkspaceUrgencyChanged;
                    root.workspaces = root.workspaces.map(workspace => workspace.id === id ? Object.assign({}, workspace, { is_urgent: urgent }) : workspace);
                }
            }
        }
    }
}
