import QtQuick
import Quickshell

// Стандартные обои рисует шейдер, поэтому они чёткие на любом экране. Свои задаёт shell.json.
Item {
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
        source: parent.file ? "file://" + parent.file : ""
        fillMode: Image.PreserveAspectCrop
        sourceSize: Qt.size(width, height)
        asynchronous: true
    }
}
