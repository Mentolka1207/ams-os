pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import qs.common

// События календаря и напоминания о них. Записывает их программа ams-calendar в ~/.config/ams/calendar.json:
// [{ "id": 1, "date": "2026-12-31", "time": "15:30", "title": "Врач", "remind": 10, "reminded": false }]
// time пустое у события на весь день, remind это минуты до начала, -1 без напоминания.
// Панель этот файл только читает. О чём она уже напомнила, лежит рядом в reminders.json: { "1": "2026-12-31 15:30 10" }.
// Событие перенесли, значит, отметка больше не подходит и напоминание придёт снова.
Singleton {
    id: root
    property var list: []
    property bool ready: false
    property var marks: ({})
    property bool marksReady: false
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

    function mark(event) {
        return event.date + " " + event.time + " " + event.remind;
    }

    function on(day) {
        const date = key(day);
        return list.filter(event => event.date === date).sort((a, b) => a.time < b.time ? -1 : a.time > b.time ? 1 : a.id - b.id);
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
            error = "В файле ~/.config/ams/calendar.json ошибка";
        }
    }

    // Напоминает и о пропущенном, пока компьютер был выключен. По одному: следующее после ответа службы.
    function check() {
        if (!ready || !marksReady || sender.running)
            return;
        // Часы панели объявляют новую минуту до полсекунды раньше срока, без этого напоминание ждало бы ещё минуту.
        const now = new Date(Math.max(Date.now(), Time.now.getTime()));
        const due = list.find(event => event.remind >= 0 && !event.reminded && marks[event.id] !== mark(event) && start(event) - event.remind * 60000 <= now);
        if (!due)
            return;
        const day = due.date === key(now) ? "Сегодня" : Time.locale.toString(start(due), "d MMMM");
        sender.event = due;
        // Срочное уведомление висит, пока его не закроют.
        sender.command = ["busctl", "--user", "--", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "Календарь", "0", "", due.title,
            due.time ? day + " в " + due.time : day, "0", "1", "urgency", "y", "2", "0"];
        sender.running = true;
    }

    Process {
        id: sender
        property var event
        // Не дошло, значит, повторим через минуту.
        onExited: code => {
            if (code !== 0)
                return;
            // Отметки удалённых событий больше не нужны.
            const marks = {};
            for (const { id } of root.list)
                if (root.marks[id])
                    marks[id] = root.marks[id];
            marks[event.id] = root.mark(event);
            root.marks = marks;
            marksFile.setText(JSON.stringify(marks, null, 2) + "\n");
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
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.load(text())
        onLoadFailed: error => {
            if (error === FileViewError.FileNotFound)
                root.load("");
            else
                root.error = "Не удалось прочитать ~/.config/ams/calendar.json";
        }
    }

    // Испорченные отметки не важны: в худшем случае напоминание придёт ещё раз.
    FileView {
        id: marksFile
        path: Settings.folder + "/reminders.json"
        blockWrites: true
        printErrors: false
        function use(text) {
            try {
                const marks = JSON.parse(text);
                root.marks = marks !== null && typeof marks === "object" ? marks : {};
            } catch (problem) {
                root.marks = {};
            }
            root.marksReady = true;
            root.check();
        }
        onLoaded: if (!root.marksReady) use(text())
        onLoadFailed: if (!root.marksReady) use("")
        onSaveFailed: console.warn("reminders.json не записался")
    }
}
