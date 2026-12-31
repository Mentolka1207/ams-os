import QtQuick
import qs.common

Flyout {
    cardWidth: 320
    onVisibleChanged: if (visible) Update.error = ""

    Label {
        text: "Обновление AMS"
        font { pixelSize: 15; bold: true }
    }

    Label {
        width: parent.width
        wrapMode: Text.Wrap
        text: Update.kind === "available" ? "Вышла AMS " + Update.detail + ". Файлы и настройки останутся на месте, прежнюю систему можно вернуть."
            : Update.kind === "running" ? Update.detail + "… Можно работать дальше, но не выключай компьютер."
            : Update.kind === "done" ? "AMS " + Update.detail + " установлена. Она заработает после перезагрузки."
            : Update.kind === "failed" ? "Не получилось: " + Update.detail
            : "Обновлений нет."
        color: Update.kind === "failed" ? Theme.danger : Theme.colors.text
    }

    ListRow {
        visible: Update.kind === "available" || Update.kind === "failed"
        icon: "update"
        text: Update.asked ? "Начинаю…" : Update.kind === "failed" ? "Попробовать ещё раз" : "Обновить"
        onClicked: Update.start()
    }

    ListRow {
        visible: Update.kind === "done"
        icon: "restart"
        text: Power.request === "reboot" ? "Перезагружаю…" : "Перезагрузить"
        onClicked: Power.ask("reboot")
    }

    Label {
        visible: text !== ""
        width: parent.width
        wrapMode: Text.Wrap
        text: Update.error || Power.error
        color: Theme.danger
    }
}
