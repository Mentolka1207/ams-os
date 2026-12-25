import QtQuick
import Quickshell
import Quickshell.Io

// Рисунки сделаны в цветах тёмной темы, здесь они заменяются на цвета действующей.
Image {
    property string name
    property int size: 18
    readonly property var paint: ({
        "#e8eef7": Theme.colors.text,
        "#7fc8ff": Theme.colors.accent,
        "#ffb86b": Theme.colors.warm,
        "#ff8b8b": Theme.colors.danger,
        // Выключенная часть значка, например пустые полоски Wi-Fi.
        "#5d6f8c": Theme.mix(Theme.colors.night, Theme.colors.muted, 0.55)
    })
    readonly property string drawing: name ? file.text() : ""

    source: drawing ? "data:image/svg+xml;utf8," + encodeURIComponent(drawing.replace(/#[0-9a-f]{6}/g, color => paint[color] ?? color)) : ""
    // Прежний рисунок остаётся, пока готовится новый.
    retainWhileLoading: true
    width: size
    height: size
    sourceSize: Qt.size(size * 2, size * 2)

    FileView {
        id: file
        path: name ? Quickshell.shellPath("icons/" + name + ".svg") : ""
        blockAllReads: true
    }
}
