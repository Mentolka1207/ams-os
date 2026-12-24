pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Просит службу ams-power выключить или перезагрузить компьютер. Слова и ответы описаны в её исходнике.
Singleton {
    id: root
    property string request: ""
    property string error: ""

    function ask(word) {
        if (request)
            return;
        error = "";
        request = word;
        socket.connected = true;
    }

    function fail(text) {
        request = "";
        error = text;
    }

    Socket {
        id: socket
        path: "/run/ams-power.sock"
        onConnectedChanged: {
            if (connected) {
                write(root.request + "\n");
                flush();
            }
        }
        // После «ok» компьютер уже выключается, просьба остаётся на экране.
        parser: SplitParser {
            onRead: line => {
                if (line === "denied")
                    root.fail("Это может только тот, кто вошёл за этим компьютером");
                else if (line !== "ok")
                    root.fail("Не получилось. Возможно, выключение запретила другая программа");
                else
                    root.accepted = true;
            }
        }
        onError: if (!root.accepted && root.request) root.fail("Служба выключения не отвечает")
    }

    property bool accepted: false
}
