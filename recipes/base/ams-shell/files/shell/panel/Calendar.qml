pragma Singleton
import QtQuick
import Quickshell
import qs.common

// Месяц, который показывает календарь: сдвиг считается от текущего.
Singleton {
    property int shift: 0
    readonly property date first: new Date(Time.now.getFullYear(), Time.now.getMonth() + shift, 1)
    readonly property string title: {
        const name = Time.locale.standaloneMonthName(first.getMonth());
        return name.charAt(0).toUpperCase() + name.slice(1) + " " + first.getFullYear();
    }
    // Шесть недель с понедельника. Дни складывает сам Date, поэтому перевод часов их не сбивает.
    readonly property var days: {
        const before = (first.getDay() + 6) % 7;
        return Array.from({ length: 42 }, (_, i) => new Date(first.getFullYear(), first.getMonth(), 1 - before + i));
    }

    function isToday(day) {
        return day.toDateString() === Time.now.toDateString();
    }
}
