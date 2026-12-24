pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Настройки пользователя: ~/.config/ams/shell.json. Файла может не быть, изменения видны сразу.
Singleton {
    readonly property string folder: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/ams"
    readonly property string wallpaper: adapter.wallpaper
    readonly property int lockAfterMinutes: adapter.lockAfterMinutes

    FileView {
        path: folder + "/shell.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()

        JsonAdapter {
            id: adapter
            property string wallpaper: ""
            property int lockAfterMinutes: 10
        }
    }
}
