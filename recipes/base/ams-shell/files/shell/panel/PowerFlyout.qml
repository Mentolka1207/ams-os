import QtQuick
import qs.common

Flyout {
    cardWidth: 260
    onVisibleChanged: if (visible) Power.error = ""

    Label {
        text: "Питание"
        font { pixelSize: 15; bold: true }
    }

    ListRow {
        icon: "restart"
        text: Power.request === "reboot" ? "Перезагружаю…" : "Перезагрузить"
        onClicked: Power.ask("reboot")
    }

    ListRow {
        icon: "power"
        text: Power.request === "poweroff" ? "Выключаю…" : "Выключить"
        onClicked: Power.ask("poweroff")
    }

    Label {
        visible: Power.error !== ""
        width: parent.width
        wrapMode: Text.Wrap
        text: Power.error
        color: Theme.danger
    }
}
