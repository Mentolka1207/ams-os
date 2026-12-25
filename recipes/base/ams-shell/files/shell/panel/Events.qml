pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.common

// События календаря и напоминания о них. Хранятся в ~/.config/ams/calendar.json:
// [{ "id": 1, "date": "2026-12-31", "time": "15:30", "title": "Врач", "remind": 10, "reminded": false }]
// time пустое у события на весь день, remind это минуты до начала, -1 без напоминания.
Singleton {
    id: root
    property var list: []
    // Пока файл не прочитан или в нём ошибка, писать в него нельзя: события бы пропали.
    property bool ready: false
    property string error: ""

    // Событие без времени для напоминаний начинается в 9:00.
    function start(event) {
        const [year, month, day] = event.date.split("-").map(Number);
        const [hour, minute] = (event.time || "09:00").split(":").map(Number);
        return new Date(year, month - 1, day, hour, minute);
    }

    function key(day) {
        return Qt.formatDate(day, "yyyy-MM-dd");
    }

    function on(day) {
        const date = key(day);
        return list.filter(event => event.date === date).sort((a, b) => a.time < b.time ? -1 : a.time > b.time ? 1 : a.id - b.id);
    }

    // «9», «930», «9:30» и «09.30» это время. Пустая строка: весь день. Остальное: null.
    function parseTime(text) {
        if (!text.trim())
            return "";
        const parts = /^(\d{1,2})[:., -]?(\d{2})?$/.exec(text.trim());
        if (!parts || parts[1] > 23 || (parts[2] ?? 0) > 59)
            return null;
        return parts[1].padStart(2, "0") + ":" + (parts[2] ?? "00");
    }

    function add(day, time, title, remind) {
        const event = { id: Math.max(0, ...list.map(e => e.id)) + 1, date: key(day), time, title, remind, reminded: false };
        // О том, что уже прошло, напоминать поздно.
        event.reminded = start(event) < new Date();
        save([...list, event]);
        check();
    }

    function remove(id) {
        save(list.filter(event => event.id !== id));
    }

    function save(events) {
        if (!ready)
            return;
        list = events;
        file.setText(JSON.stringify(events, null, 2) + "\n");
    }

    function load(text) {
        try {
            const events = text.trim() ? JSON.parse(text) : [];
            const good = Array.isArray(events) && events.every(e => Number.isInteger(e.id) && Number.isInteger(e.remind)
                && typeof e.title === "string" && /^\d{4}-\d\d-\d\d$/.test(e.date) && /^(\d\d:\d\d)?$/.test(e.time));
            if (!good)
                throw new Error("неверный формат");
            list = events;
            ready = true;
            error = "";
            check();
        } catch (problem) {
            console.warn("calendar.json:", problem);
            ready = false;
            error = "В файле ~/.config/ams/calendar.json ошибка, события не изменить";
        }
    }

    // Напоминает и о пропущенном, пока компьютер был выключен. По одному: следующее после ответа службы.
    function check() {
        if (!ready || sender.running)
            return;
        // Часы панели объявляют новую минуту до полсекунды раньше срока, без этого напоминание ждало бы ещё минуту.
        const now = new Date(Math.max(Date.now(), Time.now.getTime()));
        const due = list.find(event => event.remind >= 0 && !event.reminded && start(event) - event.remind * 60000 <= now);
        if (!due)
            return;
        const day = due.date === key(now) ? "Сегодня" : Time.locale.toString(start(due), "d MMMM");
        sender.event = due.id;
        // Срочное уведомление висит, пока его не закроют.
        sender.command = ["busctl", "--user", "--", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "Календарь", "0", "", due.title,
            due.time ? day + " в " + due.time : day, "0", "1", "urgency", "y", "2", "0"];
        sender.running = true;
    }

    Process {
        id: sender
        property int event
        // Не дошло, значит, повторим через минуту.
        onExited: code => {
            if (code !== 0)
                return;
            root.save(root.list.map(e => e.id === event ? Object.assign({}, e, { reminded: true }) : e));
            next.start();
        }
    }

    Timer {
        id: next
        interval: 50
        onTriggered: root.check()
    }

    Connections {
        target: Time
        function onNowChanged() {
            root.check();
        }
    }

    FileView {
        id: file
        path: Settings.folder + "/calendar.json"
        watchChanges: true
        blockWrites: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.load(text())
        onLoadFailed: error => {
            if (error === FileViewError.FileNotFound)
                root.load("");
            else
                root.error = "Не удалось прочитать ~/.config/ams/calendar.json";
        }
        onSaveFailed: root.error = "Не удалось сохранить события"
    }
}
