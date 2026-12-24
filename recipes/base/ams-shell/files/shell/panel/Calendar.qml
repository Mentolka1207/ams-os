pragma Singleton
import QtQuick
import Quickshell
import qs.common

// Месяц, который показывает календарь: сдвиг считается от текущего.
Singleton {
    property int shift: 0
    // Выбранный день, его события видны под месяцем.
    property date selected: new Date()
    readonly property date first: new Date(Time.now.getFullYear(), Time.now.getMonth() + shift, 1)
    readonly property string title: {
        const name = Time.locale.standaloneMonthName(first.getMonth());
        return name.charAt(0).toUpperCase() + name.slice(1) + " " + first.getFullYear();
    }
    // Полные недели с понедельника. Дни складывает сам Date, поэтому перевод часов их не сбивает.
    readonly property var days: {
        const before = (first.getDay() + 6) % 7;
        return Array.from({ length: Math.ceil((before + new Date(first.getFullYear(), first.getMonth() + 1, 0).getDate()) / 7) * 7 }, (_, i) => new Date(first.getFullYear(), first.getMonth(), 1 - before + i));
    }

    function same(a, b) {
        return a.toDateString() === b.toDateString();
    }

    // Листание выбирает сегодня или первое число.
    function show(months) {
        const now = new Date();
        shift = months;
        selected = months === 0 ? now : new Date(now.getFullYear(), now.getMonth() + months, 1);
    }

    function pick(day) {
        const now = new Date();
        shift = (day.getFullYear() - now.getFullYear()) * 12 + day.getMonth() - now.getMonth();
        selected = day;
    }
}
