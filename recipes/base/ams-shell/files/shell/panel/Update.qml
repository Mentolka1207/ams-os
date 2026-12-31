pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Обновление системы: состояние пишет ams-update, просьбу принимает служба магазина. Слова описаны в их исходниках.
Singleton {
    id: root
    readonly property string line: file.text().trim()
    readonly property string kind: line.split(" ")[0]
    readonly property string detail: line.slice(kind.length + 1)
    property bool asked: false
    property string error: ""
    // Служба закрывает соединение после ответа, Socket называет это ошибкой.
    property bool answered: false

    onLineChanged: { asked = false; error = ""; }

    function start() {
        if (asked || kind === "running")
            return;
        error = "";
        asked = true;
        answered = false;
        socket.connected = false;
        socket.connected = true;
    }

    FileView {
        id: file
        path: "/run/ams-update.state"
        watchChanges: true
        printErrors: false
        blockLoading: true
        onFileChanged: reload()
    }

    Socket {
        id: socket
        path: "/run/ams-store.sock"
        onConnectedChanged: {
            if (connected) {
                write("update\n");
                flush();
            }
        }
        parser: SplitParser {
            onRead: line => {
                root.answered = true;
                if (line.startsWith("error ")) {
                    root.asked = false;
                    root.error = line.slice(6);
                }
            }
        }
        onError: if (!root.answered) { root.asked = false; root.error = "Служба обновления не отвечает"; }
    }
}
