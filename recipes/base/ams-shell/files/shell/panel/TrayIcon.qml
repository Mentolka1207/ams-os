import QtQuick
import Quickshell
import Quickshell.Services.SystemTray
import qs.common

// Значок программы: левая кнопка открывает её, средняя второе действие, правая меню, колесо получает сама программа.
Rectangle {
    id: root
    required property var modelData
    required property var screen
    readonly property var item: modelData
    // Где искать значок, по порядку. Не нашёлся нигде: вместо него первая буква имени.
    readonly property var sources: candidates(item?.icon ?? "")
    property int attempt: 0
    onSourcesChanged: attempt = 0

    width: 28
    height: 28
    radius: 8
    color: Tray.item && Tray.item === item ? Theme.hover : mouse.containsMouse ? Theme.raised : "transparent"

    // Quickshell на месте ненайденного значка рисует фиолетовый квадрат, поэтому файлы проверяются здесь.
    function candidates(icon) {
        if (!icon.startsWith("image://icon/"))
            return icon ? [icon] : [];
        const [name, folder] = icon.slice("image://icon/".length).split("?path=");
        if (name.startsWith("/"))
            return ["file://" + name];
        const themed = Quickshell.hasThemeIcon(name) ? ["image://icon/" + name] : [];
        return folder ? [...themed, ...["svg", "png"].map(kind => "file://" + folder + "/" + name + "." + kind)] : themed;
    }

    function openMenu() {
        if (item.hasMenu)
            Tray.showMenu(item, screen, root.mapToItem(null, root.width / 2, 0).x);
    }

    Image {
        id: picture
        anchors.centerIn: parent
        width: 18
        height: 18
        sourceSize: Qt.size(36, 36)
        fillMode: Image.PreserveAspectFit
        source: root.sources[root.attempt] ?? ""
        onStatusChanged: if (status === Image.Error && root.attempt < root.sources.length) Qt.callLater(() => root.attempt++)
        visible: status === Image.Ready
    }

    Label {
        anchors.centerIn: parent
        visible: !picture.visible
        text: (root.item?.title || root.item?.id || "?").charAt(0).toUpperCase()
        font { pixelSize: 14; bold: true }
    }

    // Программа просит внимания.
    Rectangle {
        anchors { right: parent.right; top: parent.top; margins: 2 }
        width: 7
        height: 7
        radius: 4
        visible: root.item?.status === Status.NeedsAttention
        color: Theme.warm
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        onClicked: event => {
            if (event.button === Qt.RightButton || (event.button === Qt.LeftButton && root.item.onlyMenu)) {
                root.openMenu();
                return;
            }
            if (Flyouts.name === "trayMore")
                Flyouts.close();
            if (event.button === Qt.LeftButton)
                root.item.activate();
            else
                root.item.secondaryActivate();
        }
        onWheel: event => {
            if (event.angleDelta.y)
                root.item.scroll(event.angleDelta.y, false);
            if (event.angleDelta.x)
                root.item.scroll(event.angleDelta.x, true);
        }
    }
}
