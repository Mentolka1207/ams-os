pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Состояние сети из /usr/lib/ams-shell/ams-net, формат строк описан в его исходнике.
Singleton {
    id: root
    property var links: []
    property var wifi: null
    property string asking: ""
    property string error: ""
    property string connecting: ""

    readonly property var wired: links.filter(link => link.Type === "ether" && !link.Kind)
    readonly property bool wiredOnline: wired.some(link => link.OperationalState === "routable")
    readonly property bool wifiOnline: links.some(link => link.Type === "wlan" && link.OperationalState === "routable")
    readonly property var current: wifi?.networks.find(network => network.connected) ?? null
    readonly property string icon: wiredOnline ? "ethernet" : current ? signalIcon(current.signal) : wifi?.powered ? "wifi-off" : "offline"

    // Уровень в дБм: от -55 отлично, ниже -75 плохо.
    function signalIcon(dbm) {
        return dbm >= -55 ? "wifi-3" : dbm >= -67 ? "wifi-2" : dbm >= -75 ? "wifi-1" : "wifi-0";
    }

    function address(link) {
        const found = (link.Addresses ?? []).find(a => a.Family === 2);
        return found ? found.Address.join(".") : "";
    }

    function connectTo(network) {
        error = "";
        connecting = network.ssid;
        send("connect " + network.path);
    }

    function answer(password) {
        asking = "";
        send("password " + password);
    }

    function cancel() {
        if (asking)
            send("cancel");
        asking = "";
    }

    function scan() {
        send("scan");
    }

    function disconnect() {
        send("disconnect");
    }

    function send(line) {
        helper.write(line + "\n");
    }

    function read(line) {
        const message = JSON.parse(line);
        switch (message.type) {
        case "links":
            links = message.data?.Interfaces ?? [];
            break;
        case "wifi":
            wifi = message.device;
            break;
        case "ask":
            asking = message.ssid;
            break;
        case "cancelled":
            asking = "";
            break;
        case "result":
            if (!message.ok && connecting)
                error = "Не удалось подключиться к «" + connecting + "»";
            asking = "";
            connecting = "";
            break;
        }
    }

    Process {
        id: helper
        command: ["/usr/lib/ams-shell/ams-net"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.read(line)
        }
        onExited: restart.start()
    }

    Timer {
        id: restart
        interval: 2000
        onTriggered: helper.running = true
    }
}
