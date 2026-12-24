pragma Singleton
import QtQuick
import Quickshell

// Состояние Bluetooth из /usr/lib/ams-shell/ams-bt, сообщения и команды описаны в его исходнике.
Singleton {
    id: root
    property var adapter: null
    // Вопрос о сопряжении: { type: "ask" или "show", kind, device, code }.
    property var question: null
    // Что сейчас делается: путь устройства и слово команды.
    property string busy: ""
    property string action: ""
    property string error: ""

    // Окно одно на все экраны. Следить за каждым по отдельности нельзя: при переходе на другой экран
    // старое окно, закрываясь, остановило бы поиск, который начало новое.
    readonly property bool open: Flyouts.name === "bluetooth"
    onOpenChanged: {
        scan();
        if (open)
            error = "";
        else if (question)
            cancel();
    }

    readonly property var paired: sorted(true)
    readonly property var nearby: sorted(false)
    readonly property bool connected: paired.some(device => device.connected)
    readonly property string icon: !adapter?.powered ? "bluetooth-off" : connected ? "bluetooth-connected" : "bluetooth"

    // По имени, а не по силе сигнала: иначе строки прыгали бы под курсором.
    function sorted(known) {
        return (adapter?.devices ?? []).filter(device => (device.paired || device.connected) === known)
            .sort((a, b) => b.connected - a.connected || a.name.localeCompare(b.name) || (a.path < b.path ? -1 : 1));
    }

    function run(what, device) {
        if (busy)
            return;
        error = "";
        action = what;
        busy = device.path;
        helper.send(what + " " + device.path);
    }

    function power(on) {
        error = "";
        helper.send("power " + (on ? "on" : "off"));
    }

    function scan() {
        helper.send("scan " + (open ? "on" : "off"));
    }

    function answer(text) {
        question = null;
        helper.send("answer " + text);
    }

    function cancel() {
        question = null;
        helper.send("cancel");
    }

    // Состояние хранится в bluetoothd, поэтому после сбоя помощника ждать ответа уже не от кого.
    function reset() {
        question = null;
        busy = "";
        action = "";
    }

    function explain(message) {
        const device = "«" + message.device + "»";
        const reason = message.error.replace("org.bluez.Error.", "");
        // Устройство уже в нужном состоянии или само к нему идёт, например подключается сразу после сопряжения.
        if (["AlreadyConnected", "InProgress", "NotConnected", "AlreadyExists"].includes(reason) && message.action !== "power")
            return "";
        if (message.action === "power")
            return "Адаптер не отвечает";
        if (message.action === "pair") {
            if (reason === "AuthenticationCanceled")
                return "Сопряжение с " + device + " отменено";
            if (reason === "AuthenticationFailed" || reason === "AuthenticationRejected")
                return device + " не приняло код или отказалось";
            if (reason === "AuthenticationTimeout" || reason.endsWith("NoReply") || reason.endsWith("Timeout"))
                return device + " не ответило вовремя";
            return "Не удалось связаться с " + device + ". Проверь, что оно включено и готово к сопряжению";
        }
        if (message.action === "connect" && reason === "NotAvailable")
            return device + " сопряжено, но подключать у него нечего";
        if (message.action === "connect")
            return "Не удалось подключить " + device + ". Проверь, что оно включено и рядом";
        return "Не получилось: " + device;
    }

    Helper {
        id: helper
        name: "ams-bt"
        onMessage: data => {
            switch (data.type) {
            case "state":
                root.adapter = data.adapter;
                if (!data.adapter)
                    root.reset();
                break;
            case "ask":
            case "show":
                root.question = data;
                break;
            case "cancelled":
                root.question = null;
                break;
            case "result":
                // После удачного сопряжения помощник сам подключает устройство, его ответ придёт следом.
                if (data.action === "pair" && !data.error)
                    root.action = "connect";
                else
                    root.reset();
                root.error = data.error ? root.explain(data) : "";
                break;
            }
        }
        onStarted: root.scan()
        onExited: root.reset()
    }
}
