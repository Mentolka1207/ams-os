pragma Singleton
import QtQuick
import Quickshell

Singleton {
    readonly property var locale: Qt.locale("ru_RU")
    readonly property date now: clock.date
    readonly property string time: Qt.formatDateTime(clock.date, "HH:mm")
    readonly property string shortDate: locale.toString(clock.date, "ddd, d MMMM")
    readonly property string longDate: locale.toString(clock.date, "dddd, d MMMM")

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }
}
