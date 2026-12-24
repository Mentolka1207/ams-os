import QtQuick
import qs.common

// Обои под часами и паролем. Затемнение нужно, чтобы белый текст читался на любой картинке.
Item {
    property alias file: wallpaper.file

    Wallpaper {
        id: wallpaper
        anchors.fill: parent
    }

    Rectangle {
        anchors.fill: parent
        color: "#a60b1220"
    }
}
