import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.common
import qs.panel

ShellRoot {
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

    // Для проверок и своих сочетаний клавиш: quickshell -p /usr/share/ams-shell/shell.qml ipc call shell state
    IpcHandler {
        target: "shell"

        function state(): string {
            return JSON.stringify({
                layout: Niri.layoutCode,
                network: Network.icon,
                volume: Audio.available ? Audio.percent : null,
                muted: Audio.muted
            });
        }

        function toggle(name: string): void {
            Flyouts.toggle(name);
        }
    }

    // Проигрыватели могут запретить блокировку, пока идёт видео: respectInhibitors включён по умолчанию.
    IdleMonitor {
        enabled: Settings.lockAfterMinutes > 0
        timeout: Settings.lockAfterMinutes * 60
        onIsIdleChanged: if (isIdle) Quickshell.execDetached(["loginctl", "lock-session"])
    }
}
