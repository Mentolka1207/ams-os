// Ждёт сигнал Lock от logind и включает блокировку экрана.
// Сигнал посылают loginctl lock-session и ams-lock-sleep перед сном. Сочетание Win+Alt+L и панель при простое
// запускают ams-lock.service сами, без лишнего звена.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>

static int on_lock(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    char *session = NULL;
    uid_t uid;
    // Сигнал приходит о любом сеансе, чужие пропускаем.
    if (sd_bus_path_decode(sd_bus_message_get_path(m), "/org/freedesktop/login1/session", &session) <= 0)
        return 0;
    int r = sd_session_get_uid(session, &uid);
    free(session);
    if (r < 0 || uid != getuid())
        return 0;

    // Соединение открывается на один запрос: простаивающее шина пользователя сама обрывает.
    sd_bus *user_bus = NULL;
    r = sd_bus_open_user(&user_bus);
    if (r < 0) {
        fprintf(stderr, "шина D-Bus пользователя: %s\n", strerror(-r));
        return 0;
    }
    sd_bus_error start_error = SD_BUS_ERROR_NULL;
    r = sd_bus_call_method(user_bus, "org.freedesktop.systemd1", "/org/freedesktop/systemd1",
                           "org.freedesktop.systemd1.Manager", "StartUnit", &start_error, NULL, "ss",
                           "ams-lock.service", "replace");
    if (r < 0)
        fprintf(stderr, "блокировка не запустилась: %s\n",
                start_error.message ? start_error.message : strerror(-r));
    sd_bus_error_free(&start_error);
    sd_bus_flush_close_unref(user_bus);
    return 0;
}

static int check(int r, const char *what) {
    if (r < 0) {
        fprintf(stderr, "%s: %s\n", what, strerror(-r));
        exit(EXIT_FAILURE);
    }
    return r;
}

int main(void) {
    sd_bus *system_bus = NULL;
    check(sd_bus_open_system(&system_bus), "системная шина D-Bus");
    check(sd_bus_match_signal(system_bus, NULL, "org.freedesktop.login1", NULL,
                              "org.freedesktop.login1.Session", "Lock", on_lock, NULL),
          "подписка на Lock");
    for (;;) {
        if (check(sd_bus_process(system_bus, NULL), "системная шина") > 0)
            continue;
        check(sd_bus_wait(system_bus, UINT64_MAX), "ожидание");
    }
}
