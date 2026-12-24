// Общее для помощников панели: они пишут JSON в stdout по строке, читают команды из stdin
// и завершаются вместе с панелью.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <systemd/sd-event.h>

static inline void put_string(const char *s) {
    putchar('"');
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\')
            printf("\\%c", c);
        else if (c < 0x20)
            printf("\\u%04x", c);
        else
            putchar(c);
    }
    putchar('"');
}

static inline void copy(char *to, size_t size, const char *from) { snprintf(to, size, "%s", from ? from : ""); }

static inline void check(int r, const char *what) {
    if (r < 0) {
        fprintf(stderr, "%s: %s\n", what, strerror(-r));
        exit(EXIT_FAILURE);
    }
}

// Обработчик stdin для sd_event_add_io, userdata: функция, которая выполняет одну команду.
typedef void (*command_handler)(char *line);

static inline int on_input(sd_event_source *source, int fd, uint32_t revents, void *userdata) {
    static char buffer[1024];
    static size_t used;
    command_handler run = userdata;
    ssize_t got = read(fd, buffer + used, sizeof buffer - 1 - used);
    // Панель закрылась.
    if (got <= 0)
        return sd_event_exit(sd_event_source_get_event(source), 0);
    used += (size_t)got;
    char *end;
    while ((end = memchr(buffer, '\n', used))) {
        *end = 0;
        run(buffer);
        used -= (size_t)(end + 1 - buffer);
        memmove(buffer, end + 1, used);
    }
    if (used == sizeof buffer - 1)
        used = 0;
    // В командах бывают пароли.
    explicit_bzero(buffer + used, sizeof buffer - used);
    return 0;
}
