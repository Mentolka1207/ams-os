import QtQuick
import Quickshell

// Стандартные обои рисует шейдер, поэтому они чёткие на любом экране. Свои задаёт shell.json, если они не открылись, видны стандартные.
Item {
    id: root
    property string file: ""

    ShaderEffect {
        anchors.fill: parent
        visible: picture.status !== Image.Ready
        property size resolution: Qt.size(width, height)
        fragmentShader: Quickshell.shellPath("shaders/wallpaper.frag.qsb")
    }

    Image {
        id: picture
        anchors.fill: parent
        source: root.width > 0 && root.file ? "file://" + root.file : ""
        fillMode: Image.PreserveAspectCrop
        // Картинка читается сразу в размере экрана и не занимает лишнюю память.
        sourceSize: Qt.size(width * Screen.devicePixelRatio, height * Screen.devicePixelRatio)
        asynchronous: true
    }
}
