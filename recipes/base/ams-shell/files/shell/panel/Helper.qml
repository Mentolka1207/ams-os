import QtQuick
import Quickshell.Io

// Помощник из /usr/lib/ams-shell: пишет JSON по строке, понимает команды. Упавший запускается снова.
Process {
    id: root
    required property string name
    signal message(var data)

    function send(line) {
        write(line + "\n");
    }

    command: ["/usr/lib/ams-shell/" + name]
    running: true
    stdinEnabled: true
    stdout: SplitParser {
        onRead: line => root.message(JSON.parse(line))
    }
    onExited: restart.start()

    property Timer restart: Timer {
        interval: 2000
        onTriggered: root.running = true
    }
}
