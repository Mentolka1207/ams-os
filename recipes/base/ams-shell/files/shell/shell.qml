//@ pragma Env QT_WAYLAND_DISABLE_WINDOWDECORATION = 1
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.common
import qs.panel

ShellRoot {
    // Обновление меняет файлы по одному, перечитывать их на ходу нельзя.
    Component.onCompleted: {
        Quickshell.watchFiles = false;
        Theme.followSettings = true;
        painter.start();
    }

    // Те же цвета получают рамки окон niri и меню программ fuzzel.
    Process {
        id: painter
        property bool again: false
        command: ["ams-theme", "--apply"]
        onExited: if (again) { again = false; running = true; }
        function start() {
            if (running)
                again = true;
            else
                running = true;
        }
    }

    Connections {
        target: Theme
        function onColorsChanged() { painter.start(); }
    }

    Variants {
        model: Quickshell.screens

        Scope {
            id: scope
            required property var modelData

            PanelWindow {
                screen: scope.modelData
                anchors { left: true; right: true; top: true; bottom: true }
                exclusionMode: ExclusionMode.Ignore
                color: Theme.night
                WlrLayershell.namespace: "ams-wallpaper"
                WlrLayershell.layer: WlrLayer.Background

                Wallpaper {
                    anchors.fill: parent
                    file: Settings.wallpaper
                }
            }

            Panel {
                screen: scope.modelData
            }
        }
    }

    Notifications {}

    CalculatorWindow {}

    // Для проверок и своих сочетаний клавиш: quickshell -p /usr/share/ams-shell/shell.qml ipc call shell state
    IpcHandler {
        target: "shell"

        function state(): string {
            return JSON.stringify({
                theme: Theme.chosen,
                night: Theme.colors.night,
                layout: Niri.layoutCode,
                // Видимое пространство в скобках, требующее внимания с восклицательным знаком.
                workspaces: Quickshell.screens.map(screen => screen.name + ": " + Niri.workspacesOn(screen.name).map(workspace =>
                    (workspace.is_active ? "[" + workspace.idx + "]" : workspace.idx) + (workspace.is_urgent ? "!" : "")).join(" ")),
                history: History.entries.map(entry => entry.app + "|" + entry.summary + "|" + entry.body),
                unread: History.unread,
                tray: Tray.items.map(item => item.id),
                trayMenu: Tray.path.length,
                network: Network.icon,
                volume: Audio.available ? Audio.percent : null,
                muted: Audio.muted,
                backlight: Backlight.available ? Backlight.percent : null,
                battery: Battery.available ? Battery.percent + "% " + Battery.status + ". " + Battery.estimate : null,
                bluetooth: Bluetooth.adapter ? Bluetooth.icon : null,
                bluetoothDevices: [...Bluetooth.paired, ...Bluetooth.nearby].map(device => device.name),
                bluetoothQuestion: Bluetooth.question ? (Bluetooth.question.kind ?? "show") + " " + Bluetooth.question.code : null,
                bluetoothError: Bluetooth.error,
                bluetoothBlocked: Bluetooth.adapter?.blocked ?? false,
                calendar: Calendar.title,
                events: Events.on(Calendar.selected).map(event => event.time + " " + event.title),
                calculator: Calculator.visible ? Calculator.expression : null,
                calculatorError: Calculator.error,
                powerError: Power.error
            });
        }

        function toggle(name: string): void {
            if (name === "calculator")
                Calculator.visible = !Calculator.visible;
            else
                Flyouts.toggle(name);
        }

        function calculate(expression: string): string {
            return Calculator.format(Calculator.evaluate(expression));
        }
    }

    // Проигрыватели могут запретить блокировку, пока идёт видео: respectInhibitors включён по умолчанию.
    // На каждое значение свой монитор: Quickshell 0.3.2 после смены timeout может следить за удалённым счётчиком.
    Variants {
        model: [Settings.lockAfterMinutes].filter(minutes => minutes > 0)

        IdleMonitor {
            required property int modelData
            timeout: modelData * 60
            onIsIdleChanged: if (isIdle) Quickshell.execDetached(["systemctl", "--user", "--no-block", "start", "ams-lock.service"])
        }
    }
}
