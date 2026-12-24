import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Wayland
import qs.common
import qs.login

// Блокировка по протоколу ext-session-lock: пока она не снята, niri не показывает окна и не отдаёт им ввод.
ShellRoot {
    // Обновление меняет файлы по одному, перечитывать их на ходу нельзя.
    Component.onCompleted: Quickshell.watchFiles = false

    id: root
    property string error
    property string pending

    function unlock() {
        lock.locked = false;
        // Процесс должен дожить до ответа niri, иначе экран останется закрытым.
        quit.start();
    }

    Timer {
        id: quit
        interval: 200
        onTriggered: Qt.quit()
    }

    // systemd считает блокировку включённой, только когда закрыты все экраны.
    Process {
        id: ready
        command: ["systemd-notify", "--ready"]
    }

    PamContext {
        id: pam
        config: "ams-lock"
        onPamMessage: if (responseRequired) respond(root.pending)
        onCompleted: result => {
            root.pending = "";
            if (result === PamResult.Success)
                root.unlock();
            else
                root.error = result === PamResult.MaxTries ? "Слишком много попыток" : "Неверный пароль";
        }
        onError: {
            root.pending = "";
            root.error = "Проверить пароль не удалось";
        }
    }

    WlSessionLock {
        id: lock
        locked: true
        onSecureChanged: if (secure) ready.running = true

        WlSessionLockSurface {
            color: Theme.night

            Backdrop {
                anchors.fill: parent
                file: Settings.wallpaper
            }

            BigClock {
                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: parent.height * 0.16 }
            }

            LoginForm {
                id: form
                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: parent.height * 0.56 }
                user: Quickshell.env("USER") ?? ""
                error: root.error
                busy: pam.active
                onEdited: root.error = ""
                onSubmitted: password => {
                    root.error = "";
                    root.pending = password;
                    pam.start();
                }

                Connections {
                    target: pam
                    function onActiveChanged() {
                        if (!pam.active)
                            form.reset();
                    }
                }
            }
        }
    }
}
