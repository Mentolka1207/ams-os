// Выключает и перезагружает компьютер по просьбе панели. polkit в AMS нет, поэтому logind слушает только root.
// systemd запускает программу на каждое соединение с /run/ams-power.sock. Она читает одно слово, poweroff или
// reboot, и отвечает «ok», «denied» (просит не тот, кто сидит за компьютером) или «failed».
#define _GNU_SOURCE  // struct ucred
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>

// Из org.freedesktop.login1(5): запреты systemd-inhibit действуют и для root.
#define SD_LOGIND_ROOT_CHECK_INHIBITORS (UINT64_C(1) << 0)

static const char *handle(void) {
    // Панель работает под user@.service, а не в самом сеансе, поэтому спрашиваем о пользователе, а не о процессе.
    struct ucred peer;
    socklen_t size = sizeof peer;
    if (getsockopt(STDIN_FILENO, SOL_SOCKET, SO_PEERCRED, &peer, &size) < 0)
        return "failed";
    if (sd_uid_is_on_seat(peer.uid, 1, "seat0") <= 0) {
        fprintf(stderr, "отказ: пользователь %u не за компьютером\n", peer.uid);
        return "denied";
    }

    char word[16];
    if (!fgets(word, sizeof word, stdin))
        return "failed";
    const char *method = !strcmp(word, "poweroff\n") ? "PowerOffWithFlags"
                         : !strcmp(word, "reboot\n") ? "RebootWithFlags"
                                                     : NULL;
    if (!method)
        return "failed";

    sd_bus *bus = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    int r = sd_bus_open_system(&bus);
    if (r >= 0)
        r = sd_bus_call_method(bus, "org.freedesktop.login1", "/org/freedesktop/login1",
                               "org.freedesktop.login1.Manager", method, &error, NULL, "t",
                               SD_LOGIND_ROOT_CHECK_INHIBITORS);
    if (r < 0)
        fprintf(stderr, "%s: %s\n", method, error.message ? error.message : strerror(-r));
    else
        fprintf(stderr, "%s по просьбе пользователя %u\n", method, peer.uid);
    sd_bus_error_free(&error);
    sd_bus_flush_close_unref(bus);
    return r < 0 ? "failed" : "ok";
}

int main(void) {
    puts(handle());
    return 0;
}
