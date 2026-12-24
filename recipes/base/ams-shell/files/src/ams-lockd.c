// Ждёт сигнал Lock от logind и включает блокировку экрана.
// Сигнал посылают loginctl lock-session, сочетание Win+Alt+L, панель при простое и ams-lock-sleep перед сном.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>

static int on_lock(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    sd_bus *user_bus = userdata;
    char *session = NULL;
    uid_t uid;
    // Сигнал приходит о любом сеансе, чужие пропускаем.
    if (sd_bus_path_decode(sd_bus_message_get_path(m), "/org/freedesktop/login1/session", &session) <= 0)
        return 0;
    int r = sd_session_get_uid(session, &uid);
    free(session);
    if (r < 0 || uid != getuid())
        return 0;

    sd_bus_error start_error = SD_BUS_ERROR_NULL;
    r = sd_bus_call_method(user_bus, "org.freedesktop.systemd1", "/org/freedesktop/systemd1",
                           "org.freedesktop.systemd1.Manager", "StartUnit", &start_error, NULL, "ss",
                           "ams-lock.service", "replace");
    if (r < 0)
        fprintf(stderr, "блокировка не запустилась: %s\n",
                start_error.message ? start_error.message : strerror(-r));
    sd_bus_error_free(&start_error);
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
    sd_bus *system_bus = NULL, *user_bus = NULL;
    check(sd_bus_open_system(&system_bus), "системная шина D-Bus");
    check(sd_bus_open_user(&user_bus), "шина D-Bus пользователя");
    check(sd_bus_match_signal(system_bus, NULL, "org.freedesktop.login1", NULL,
                              "org.freedesktop.login1.Session", "Lock", on_lock, user_bus),
          "подписка на Lock");
    for (;;) {
        // На шине пользователя ответов не ждём, но входящие сообщения надо забирать.
        while (check(sd_bus_process(user_bus, NULL), "шина пользователя") > 0)
            ;
        if (check(sd_bus_process(system_bus, NULL), "системная шина") > 0)
            continue;
        check(sd_bus_wait(system_bus, UINT64_MAX), "ожидание");
    }
}
