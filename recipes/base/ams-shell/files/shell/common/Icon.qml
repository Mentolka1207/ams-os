import QtQuick
import Quickshell

Image {
    property string name
    property int size: 18
    source: name ? Quickshell.shellPath("icons/" + name + ".svg") : ""
    width: size
    height: size
    sourceSize: Qt.size(size * 2, size * 2)
}
