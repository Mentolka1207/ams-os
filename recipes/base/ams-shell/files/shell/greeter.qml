import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Greetd
import Quickshell.Wayland
import qs.common
import qs.login

// Экран входа. Работает под пользователем greeter внутри niri, пароль проверяет greetd.
ShellRoot {
    id: root
    property string error
    property string pending
    property bool busy: false
    property int selected: 0
    readonly property var users: people(passwd.text())
    readonly property var user: users[selected] ?? null

    // Обычные пользователи с настоящей оболочкой, как в login.defs: от 1000 до 60000.
    function people(text) {
        return text.split("\n").map(line => line.split(":"))
            .filter(p => p.length === 7 && p[2] >= 1000 && p[2] <= 60000 && !/(nologin|false)$/.test(p[6]))
            .map(p => ({ login: p[0], name: p[4].split(",")[0] || p[0] }));
    }

    function fail(text) {
        pending = "";
        error = text;
        busy = false;
    }

    FileView {
        id: passwd
        path: "/etc/passwd"
        blockLoading: true
    }

    // Кто входил прошлым, того предлагаем первым.
    FileView {
        id: last
        path: "/var/lib/greeter/last-user"
        blockLoading: true
        blockWrites: true
        printErrors: false
    }

    Component.onCompleted: {
        selected = Math.max(0, users.findIndex(u => u.login === last.text().trim()));
        Quickshell.watchFiles = false;
    }

    // По этому файлу /usr/lib/ams-shell/greeter узнаёт, что графика работает.
    FileView {
        id: readyFile
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/ams-greeter-ready"
        preload: false
        printErrors: false
    }

    Connections {
        target: Greetd

        function onAuthMessage(message, isError, responseRequired, echoResponse) {
            if (responseRequired)
                Greetd.respond(root.pending);
            else if (isError)
                root.error = message;
        }

        function onAuthFailure(message) {
            root.fail("Неверный пароль");
        }

        function onReadyToLaunch() {
            root.pending = "";
            last.setText(root.user.login + "\n");
            Greetd.launch(["niri-session"], ["XDG_SESSION_TYPE=wayland", "XDG_CURRENT_DESKTOP=niri"]);
        }

        function onError(error) {
            console.warn("greetd:", error);
            // После неверного пароля Quickshell отменяет сеанс, и greetd отвечает ошибкой уже на отмену.
            if (root.busy)
                root.fail("Служба входа не отвечает");
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: window
            required property var modelData
            readonly property bool primary: modelData === Quickshell.screens[0]

            screen: modelData
            anchors { left: true; right: true; top: true; bottom: true }
            exclusionMode: ExclusionMode.Ignore
            color: Theme.night
            WlrLayershell.namespace: "ams-greeter"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: primary ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

            Backdrop {
                anchors.fill: parent
                file: Settings.wallpaper
            }

            // Кадр считается показанным, только когда его нарисовала видеокарта.
            FrameAnimation {
                running: window.primary && !root.shown
                onTriggered: {
                    if (currentFrame < 2)
                        return;
                    root.shown = true;
                    readyFile.setText("ready\n");
                }
            }

            BigClock {
                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: parent.height * 0.16 }
            }

            LoginForm {
                id: form
                visible: window.primary && root.user !== null
                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: parent.height * 0.56 }
                user: root.user?.name ?? ""
                error: root.error
                busy: root.busy
                onEdited: root.error = ""
                onSubmitted: password => {
                    root.error = "";
                    root.busy = true;
                    root.pending = password;
                    Greetd.createSession(root.user.login);
                }

                Connections {
                    target: root
                    function onBusyChanged() {
                        if (!root.busy)
                            form.reset();
                    }
                }
            }

            Label {
                visible: window.primary && root.user === null
                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: parent.height * 0.6 }
                text: "Пользователей нет. Консоль: Ctrl+Alt+F2"
            }

            // Выбор пользователя нужен, только если их несколько.
            Row {
                visible: window.primary && root.users.length > 1
                anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 48 }
                spacing: 10

                Repeater {
                    model: root.users

                    Rectangle {
                        required property var modelData
                        required property int index
                        width: name.implicitWidth + 28
                        height: 34
                        radius: Theme.radius
                        color: index === root.selected ? Theme.hover : Theme.surface
                        border.color: index === root.selected ? Theme.accent : Theme.line

                        Label {
                            id: name
                            anchors.centerIn: parent
                            text: parent.modelData.name
                        }

                        MouseArea {
                            anchors.fill: parent
                            enabled: !root.busy
                            onClicked: {
                                root.selected = parent.index;
                                root.error = "";
                                form.reset();
                            }
                        }
                    }
                }
            }
        }
    }

    property bool shown: false
}
