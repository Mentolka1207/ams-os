pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Настройки пользователя: ~/.config/ams/shell.json. Обои для всех, и для экрана входа тоже: /etc/ams/shell.json.
// Файлов может не быть, изменения видны сразу.
Singleton {
    readonly property string folder: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/ams"
    readonly property string wallpaper: adapter.wallpaper || common.wallpaper
    readonly property int lockAfterMinutes: adapter.lockAfterMinutes
    readonly property string theme: adapter.theme
    readonly property bool glass: adapter.glass

    // Первый кадр панели сразу в нужной теме.
    Component.onCompleted: own.waitForJob()

    FileView {
        id: own
        path: folder + "/shell.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()

        JsonAdapter {
            id: adapter
            property string wallpaper: ""
            property int lockAfterMinutes: 10
            property string theme: ""
            property bool glass: true
        }
    }

    FileView {
        path: "/etc/ams/shell.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()

        JsonAdapter {
            id: common
            property string wallpaper: ""
        }
    }
}
