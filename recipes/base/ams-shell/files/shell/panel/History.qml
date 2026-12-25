pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Notifications

// История уведомлений до выхода из сеанса. Файл лежит в /run/user, то есть в памяти, и переживает только перезапуск панели.
// Записи свои: само уведомление исчезает, как только его закрыли.
Singleton {
    id: root
    readonly property int most: 100
    // Новые сверху: key, app, summary, body, time, urgent.
    property var entries: []
    property int unread: 0
    // Пока окно истории открыто, новое считается прочитанным, а карточки спрятаны.
    readonly property bool open: Flyouts.name === "notifications"
    // Ещё не закрытые уведомления по key: только у них работают кнопки.
    property var live: ({})

    // Папка сеанса прежняя и после выхода, если пользователь остался ещё где-то. Новый сеанс узнаётся по сокету niri.
    readonly property string session: Quickshell.env("NIRI_SOCKET") ?? ""

    onOpenChanged: if (open) { unread = 0; save.restart(); }

    function add(notification) {
        if (notification.transient)
            return;
        const key = Date.now() + "-" + notification.id;
        const show = () => put(key, notification);
        // Программа может поменять уже показанное уведомление, запись остаётся одна.
        for (const change of [notification.summaryChanged, notification.bodyChanged, notification.urgencyChanged])
            change.connect(() => Qt.callLater(show));
        notification.closed.connect(() => {
            const rest = Object.assign({}, live);
            delete rest[key];
            live = rest;
        });
        live = Object.assign({}, live, { [key]: notification });
        show();
    }

    function put(key, notification) {
        // Пока вызов ждал, уведомление могли закрыть или убрать из истории.
        if (live[key] !== notification)
            return;
        const known = entries.some(entry => entry.key === key);
        const entry = {
            key: key, app: notification.appName, summary: notification.summary.slice(0, 200), body: notification.body.slice(0, 1000),
            time: Date.now(), urgent: notification.urgency === NotificationUrgency.Critical
        };
        entries = [entry, ...entries.filter(other => other.key !== key)].slice(0, most);
        if (!open && !known)
            unread = Math.min(unread + 1, most);
        save.restart();
    }

    function remove(key) {
        entries = entries.filter(entry => entry.key !== key);
        live[key]?.dismiss();
        save.restart();
    }

    function clear() {
        const waiting = Object.values(live);
        entries = [];
        unread = 0;
        waiting.forEach(notification => notification.dismiss());
        save.restart();
    }

    function when(time) {
        const date = new Date(time);
        return Qt.formatDateTime(date, date.toDateString() === new Date().toDateString() ? "HH:mm" : "dd.MM HH:mm");
    }

    Component.onCompleted: {
        try {
            const saved = JSON.parse(file.text());
            if (saved.session === session && Array.isArray(saved.entries)) {
                entries = saved.entries;
                unread = saved.unread;
                return;
            }
        } catch (error) {
            // Файла ещё нет.
        }
        // Чужое удаляется сразу, а не с первым новым уведомлением.
        save.restart();
    }

    // Несколько изменений подряд записываются один раз.
    Timer {
        id: save
        interval: 200
        onTriggered: file.setText(JSON.stringify({ session: root.session, unread: root.unread, entries: root.entries }))
    }

    FileView {
        id: file
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/ams/notifications.json"
        blockLoading: true
        printErrors: false
    }
}
