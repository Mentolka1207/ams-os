pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Тему выбирают в «Настройках», файлы описаны в ams-app-sdk, core/ColorTheme.cs: правила проверки здесь и там одни и те же.
// Файл с любой ошибкой не принимается целиком, вместо него работает тёмная тема.
Singleton {
    // Включает только панель. Вход и блокировка всегда тёмные.
    property bool followSettings: false

    readonly property var dark: ({
        night: "#0b1220", surface: "#121b2c", raised: "#1e2a40", hover: "#2a3a57", line: "#2b3b58",
        text: "#e8eef7", muted: "#9fb0c8", accent: "#7fc8ff", warm: "#ffb86b", danger: "#ff8b8b"
    })
    // Имя файла без .json. Путь здесь не принимается.
    readonly property string chosen: followSettings && /^[^.\/][^\/]*$/.test(Settings.theme) ? Settings.theme : ""
    readonly property var colors: (chosen && (ready.text() ? parse(ready.text()) : parse(own.text()))) || dark

    readonly property color night: colors.night
    readonly property color surface: "#e6" + colors.surface.slice(1)
    readonly property color raised: colors.raised
    readonly property color hover: colors.hover
    readonly property color line: colors.line
    readonly property color text: colors.text
    readonly property color muted: colors.muted
    readonly property color accent: colors.accent
    readonly property color warm: colors.warm
    readonly property color danger: colors.danger

    readonly property string font: "DejaVu Sans"
    readonly property int textSize: 13
    readonly property int smallSize: 11
    readonly property int radius: 12
    readonly property int panelHeight: 36

    function parse(text) {
        try {
            const theme = JSON.parse(text);
            const good = Object.keys(dark).every(key => typeof theme.colors[key] === "string" && /^#[0-9a-fA-F]{6}$/.test(theme.colors[key]));
            return good && (theme.base === "light" || theme.base === "dark") ? theme.colors : null;
        } catch (error) {
            return null;
        }
    }

    // Смесь двух цветов: 0 это первый, 1 второй.
    function mix(from, to, share) {
        const part = (color, i) => parseInt(color.slice(i, i + 2), 16);
        return "#" + [1, 3, 5].map(i => Math.round(part(from, i) + (part(to, i) - part(from, i)) * share).toString(16).padStart(2, "0")).join("");
    }

    // Чтение не откладывается, иначе при смене темы мелькала бы тёмная.
    FileView {
        id: ready
        path: chosen ? "/usr/share/ams/themes/" + chosen + ".json" : ""
        blockAllReads: true
        printErrors: false
    }

    FileView {
        id: own
        path: chosen ? Settings.folder + "/themes/" + chosen + ".json" : ""
        blockAllReads: true
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
    }
}
