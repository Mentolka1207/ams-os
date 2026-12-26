pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Тему выбирают в «Настройках», файлы описаны в ams-app-sdk, core/ColorTheme.cs: правила проверки здесь и там одни и те же.
// Файл с любой ошибкой не принимается целиком, вместо него работает тёмная тема.
Singleton {
    // Включает только панель. Вход и блокировка всегда тёмные и без стекла.
    property bool followSettings: false

    readonly property var dark: ({
        night: "#0b1220", surface: "#121b2c", raised: "#1e2a40", hover: "#2a3a57", line: "#2b3b58",
        text: "#e8eef7", muted: "#9fb0c8", accent: "#7fc8ff", warm: "#ffb86b", danger: "#ff8b8b"
    })
    // Имя файла без .json. Путь здесь не принимается.
    readonly property string chosen: followSettings && /^[^.\/][^\/]*$/.test(Settings.theme) ? Settings.theme : ""
    readonly property var theme: (chosen && (ready.text() ? parse(ready.text()) : parse(own.text()))) || ({ base: "dark", colors: dark })
    readonly property var colors: theme.colors

    // Стекло: размытые обои под полупрозрачные слои кладёт niri. Те же правила и числа в ams-app-sdk, ColorTheme.Glass.
    readonly property bool glass: followSettings && Settings.glass
    readonly property var look: glass ? glassOf(colors) : null
    readonly property real cardShare: 0.5
    readonly property real raisedShare: 0.6
    readonly property real hoverShare: 0.7

    readonly property color night: colors.night
    readonly property color surface: "#e6" + colors.surface.slice(1)
    // Панель, окна под ней и карточки уведомлений.
    readonly property color bar: look ? layer(colors.night, look.sheet) : surface
    readonly property color sheet: look ? layer(colors.night, look.sheet) : night
    readonly property color edge: !glass ? line : theme.base === "light" ? "#b3ffffff" : "#33ffffff"
    readonly property color raised: glass ? layer(colors.raised, raisedShare) : colors.raised
    readonly property color hover: glass ? layer(colors.hover, hoverShare) : colors.hover
    readonly property color line: glass ? layer(colors.line, hoverShare) : colors.line
    readonly property color text: colors.text
    readonly property color muted: (look ?? colors).muted
    readonly property color accent: (look ?? colors).accent
    readonly property color warm: (look ?? colors).warm
    readonly property color danger: (look ?? colors).danger

    readonly property string font: "DejaVu Sans"
    readonly property int textSize: 13
    readonly property int smallSize: 11
    readonly property int radius: 12
    readonly property int panelHeight: 36

    function parse(text) {
        try {
            const theme = JSON.parse(text);
            const good = Object.keys(dark).every(key => typeof theme.colors[key] === "string" && /^#[0-9a-fA-F]{6}$/.test(theme.colors[key]));
            return good && (theme.base === "light" || theme.base === "dark") ? theme : null;
        } catch (error) {
            return null;
        }
    }

    // Смесь двух цветов: 0 это первый, 1 второй.
    function mix(from, to, share) {
        const part = (color, i) => parseInt(color.slice(i, i + 2), 16);
        return "#" + [1, 3, 5].map(i => Math.round(part(from, i) + (part(to, i) - part(from, i)) * share).toString(16).padStart(2, "0")).join("");
    }

    function layer(color, share) {
        return "#" + Math.round(share * 255).toString(16).padStart(2, "0") + color.slice(1);
    }

    // Контраст по WCAG 2.2, от 1 до 21.
    function contrast(one, two) {
        const light = color => [0.2126, 0.7152, 0.0722].reduce((sum, weight, i) => {
            const part = parseInt(color.slice(1 + i * 2, 3 + i * 2), 16) / 255;
            return sum + weight * (part <= 0.04045 ? part / 12.92 : Math.pow((part + 0.055) / 1.055, 2.4));
        }, 0);
        const [a, b] = [light(one), light(two)];
        return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    }

    // Надписи сверяются с белыми и чёрными обоями: бледные сдвигаются к цвету текста, а если не читается сам текст, стекло становится плотнее.
    function glassOf(colors) {
        const backs = sheet => {
            const found = [];
            for (const behind of ["#000000", "#ffffff"]) {
                const pane = mix(behind, colors.night, sheet);
                for (const under of [pane, mix(pane, colors.surface, cardShare)])
                    found.push(under, mix(under, colors.raised, raisedShare), mix(under, colors.hover, hoverShare));
            }
            return found;
        };
        const worst = (color, all) => Math.min(...all.map(back => contrast(color, back)));
        const enough = Math.min(4.5, worst(colors.text, backs(1)));
        let step = 37;
        while (step < 50 && worst(colors.text, backs(step / 50)) < enough)
            step++;
        const all = backs(step / 50);
        const result = { sheet: step / 50 };
        for (const key of ["muted", "accent", "warm", "danger"]) {
            result[key] = colors.text;
            for (let i = 0; i < 50; i++) {
                const color = mix(colors[key], colors.text, i / 50);
                if (worst(color, all) >= 4.5) {
                    result[key] = color;
                    break;
                }
            }
        }
        return result;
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
