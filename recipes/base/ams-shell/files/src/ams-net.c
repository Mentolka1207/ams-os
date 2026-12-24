// Сеть для панели: проводные подключения от systemd-networkd и Wi-Fi от iwd.
//
// Пишет в stdout по одному JSON в строке:
//   {"type":"links","data":{...}}         ответ networkd Describe
//   {"type":"wifi","device":null|{...}}   состояние Wi-Fi и список сетей
//   {"type":"ask","ssid":"..."}           iwd просит пароль сети
//   {"type":"result","ok":true|false}     чем кончилось подключение
// Читает из stdin команды: scan, connect <путь сети>, disconnect, password <пароль>, cancel.
// Пароль идёт через stdin, а не через аргументы: аргументы видны всем пользователям.
#include <errno.h>
#include <poll.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-event.h>

#define IWD "net.connman.iwd"
#define AGENT_PATH "/org/ams/shell/agent"
#define MAX_NETWORKS 64

struct network {
    char path[256], name[128], type[16];
    bool connected, known;
    int signal;  // сотые доли дБм, 0 если сети сейчас не видно
};

static sd_event *event;
static sd_bus *bus;
static sd_event_source *refresh_timer;
static sd_bus_message *password_request;
static char station[256];
static bool agent_registered;

static void put_string(const char *s) {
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

static void copy(char *to, size_t size, const char *from) { snprintf(to, size, "%s", from ? from : ""); }

// Вызов без автозапуска: если iwd или networkd не работает, будить их панель не должна.
static int call(const char *service, const char *path, const char *interface, const char *method,
                sd_bus_message **reply) {
    sd_bus_message *m = NULL;
    int r = sd_bus_message_new_method_call(bus, &m, service, path, interface, method);
    if (r >= 0)
        r = sd_bus_message_set_auto_start(m, false);
    if (r >= 0)
        r = sd_bus_call(bus, m, 5 * 1000000, NULL, reply);
    sd_bus_message_unref(m);
    return r;
}

static void print_links(void) {
    sd_bus_message *reply = NULL;
    const char *json = NULL;
    if (call("org.freedesktop.network1", "/org/freedesktop/network1", "org.freedesktop.network1.Manager",
             "Describe", &reply) >= 0)
        sd_bus_message_read(reply, "s", &json);
    printf("{\"type\":\"links\",\"data\":%s}\n", json ? json : "null");
    sd_bus_message_unref(reply);
}

static int on_agent_registered(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    agent_registered = !sd_bus_message_is_method_error(m, NULL);
    return 0;
}

struct wifi {
    char station[256], device[256], state[32], interface[32];
    bool scanning, powered;
    struct network networks[MAX_NETWORKS];
    size_t count;
};

// Свойства одного объекта iwd. Нужны строки, пути и логические значения, остальное пропускаем.
static int read_properties(sd_bus_message *m, struct wifi *w, struct network *n, const char *interface) {
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    while (r >= 0 && (r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key, *contents, *text = NULL;
        int flag = 0;
        char type;
        if ((r = sd_bus_message_read(m, "s", &key)) < 0 || (r = sd_bus_message_peek_type(m, &type, &contents)) < 0)
            return r;
        if (!strcmp(contents, "s") || !strcmp(contents, "o"))
            r = sd_bus_message_read(m, "v", contents, &text);
        else if (!strcmp(contents, "b"))
            r = sd_bus_message_read(m, "v", contents, &flag);
        else
            r = sd_bus_message_skip(m, "v");
        if (r < 0)
            return r;

        if (!strcmp(interface, IWD ".Station")) {
            if (!strcmp(key, "State")) copy(w->state, sizeof w->state, text);
            if (!strcmp(key, "Scanning")) w->scanning = flag;
        } else if (!strcmp(interface, IWD ".Network")) {
            if (!strcmp(key, "Name")) copy(n->name, sizeof n->name, text);
            if (!strcmp(key, "Type")) copy(n->type, sizeof n->type, text);
            if (!strcmp(key, "Connected")) n->connected = flag;
            if (!strcmp(key, "KnownNetwork")) n->known = true;
        } else if (!strcmp(interface, IWD ".Device")) {
            if (!strcmp(key, "Name")) copy(w->interface, sizeof w->interface, text);
            if (!strcmp(key, "Powered")) w->powered = flag;
        }
        if ((r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    return r < 0 ? r : sd_bus_message_exit_container(m);
}

static int read_objects(sd_bus_message *m, struct wifi *w) {
    int r = sd_bus_message_enter_container(m, 'a', "{oa{sa{sv}}}");
    while (r >= 0 && (r = sd_bus_message_enter_container(m, 'e', "oa{sa{sv}}")) > 0) {
        const char *path;
        struct network n = {0};
        bool is_network = false;
        if ((r = sd_bus_message_read(m, "o", &path)) < 0 ||
            (r = sd_bus_message_enter_container(m, 'a', "{sa{sv}}")) < 0)
            return r;
        while ((r = sd_bus_message_enter_container(m, 'e', "sa{sv}")) > 0) {
            const char *interface;
            if ((r = sd_bus_message_read(m, "s", &interface)) < 0)
                return r;
            if (!strcmp(interface, IWD ".Station")) copy(w->station, sizeof w->station, path);
            if (!strcmp(interface, IWD ".Device")) copy(w->device, sizeof w->device, path);
            if (!strcmp(interface, IWD ".Network")) is_network = true;
            if ((r = read_properties(m, w, &n, interface)) < 0 || (r = sd_bus_message_exit_container(m)) < 0)
                return r;
        }
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0 || (r = sd_bus_message_exit_container(m)) < 0)
            return r;
        if (is_network && w->count < MAX_NETWORKS) {
            copy(n.path, sizeof n.path, path);
            w->networks[w->count++] = n;
        }
    }
    return r;
}

// Порядок и уровень сигнала iwd отдаёт отдельно. Сети не из этого списка сейчас не видны.
static void print_networks(struct wifi *w) {
    sd_bus_message *reply = NULL;
    const char *path;
    int16_t signal;
    bool first = true;
    if (!w->station[0] || call(IWD, w->station, IWD ".Station", "GetOrderedNetworks", &reply) < 0 ||
        sd_bus_message_enter_container(reply, 'a', "(on)") < 0) {
        sd_bus_message_unref(reply);
        return;
    }
    while (sd_bus_message_read(reply, "(on)", &path, &signal) > 0)
        for (size_t i = 0; i < w->count; i++) {
            struct network *n = &w->networks[i];
            if (strcmp(n->path, path))
                continue;
            printf("%s{\"path\":", first ? "" : ",");
            put_string(n->path);
            printf(",\"ssid\":");
            put_string(n->name);
            printf(",\"security\":");
            put_string(n->type);
            printf(",\"connected\":%s,\"known\":%s,\"signal\":%d}", n->connected ? "true" : "false",
                   n->known ? "true" : "false", signal / 100);
            first = false;
        }
    sd_bus_message_unref(reply);
}

static void print_wifi(void) {
    static struct wifi w;
    sd_bus_message *reply = NULL;
    memset(&w, 0, sizeof w);
    if (call(IWD, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", &reply) < 0 ||
        read_objects(reply, &w) < 0 || !w.device[0]) {
        sd_bus_message_unref(reply);
        station[0] = 0;
        agent_registered = false;
        puts("{\"type\":\"wifi\",\"device\":null}");
        return;
    }
    sd_bus_message_unref(reply);
    copy(station, sizeof station, w.station);
    if (!agent_registered)
        sd_bus_call_method_async(bus, NULL, IWD, "/net/connman/iwd", IWD ".AgentManager", "RegisterAgent",
                                 on_agent_registered, NULL, "o", AGENT_PATH);
    printf("{\"type\":\"wifi\",\"device\":{\"interface\":");
    put_string(w.interface);
    printf(",\"state\":");
    put_string(w.state);
    printf(",\"powered\":%s,\"scanning\":%s,\"networks\":[", w.powered ? "true" : "false",
           w.scanning ? "true" : "false");
    print_networks(&w);
    puts("]}}");
}

static int refresh(sd_event_source *source, uint64_t usec, void *userdata) {
    print_links();
    print_wifi();
    return 0;
}

// Сигналы приходят пачками, поэтому перечитываем состояние один раз, когда пачка кончилась.
static int on_change(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    uint64_t now;
    sd_event_now(event, CLOCK_MONOTONIC, &now);
    sd_event_source_set_time(refresh_timer, now + 100000);
    sd_event_source_set_enabled(refresh_timer, SD_EVENT_ONESHOT);
    return 0;
}

static int on_iwd_owner(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    agent_registered = false;
    return on_change(m, userdata, error);
}

static void answer_password(const char *password) {
    if (!password_request)
        return;
    if (password)
        sd_bus_reply_method_return(password_request, "s", password);
    else
        sd_bus_reply_method_errorf(password_request, IWD ".Agent.Error.Canceled", "Отменено");
    password_request = sd_bus_message_unref(password_request);
}

static int agent_password(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path;
    char *name = NULL;
    int r = sd_bus_message_read(m, "o", &path);
    if (r < 0)
        return r;
    answer_password(NULL);
    password_request = sd_bus_message_ref(m);
    sd_bus_get_property_string(bus, IWD, path, IWD ".Network", "Name", NULL, &name);
    printf("{\"type\":\"ask\",\"ssid\":");
    put_string(name ? name : "");
    puts("}");
    free(name);
    return 1;
}

// Сети предприятий настраивают файлом в /var/lib/iwd, спросить логин панель пока не умеет.
static int agent_refuse(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    return sd_bus_reply_method_errorf(m, IWD ".Agent.Error.Canceled", "Не поддерживается");
}

static int agent_cancel(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    password_request = sd_bus_message_unref(password_request);
    puts("{\"type\":\"cancelled\"}");
    return sd_bus_reply_method_return(m, NULL);
}

static int agent_release(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    agent_registered = false;
    return sd_bus_reply_method_return(m, NULL);
}

static const sd_bus_vtable agent[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("RequestPassphrase", "o", "s", agent_password, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestPrivateKeyPassphrase", "o", "s", agent_refuse, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestUserNameAndPassword", "o", "ss", agent_refuse, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestUserPassword", "os", "s", agent_refuse, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Cancel", "s", "", agent_cancel, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Release", "", "", agent_release, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_VTABLE_END,
};

static int on_connected(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    bool ok = !sd_bus_message_is_method_error(m, NULL);
    if (!ok)
        fprintf(stderr, "подключение: %s\n", sd_bus_message_get_error(m)->name);
    printf("{\"type\":\"result\",\"ok\":%s}\n", ok ? "true" : "false");
    return on_change(m, userdata, error);
}

static void connect_network(const char *path) {
    sd_bus_message *m = NULL;
    // Человек вводит пароль дольше, чем обычные 25 секунд ожидания.
    if (sd_bus_message_new_method_call(bus, &m, IWD, path, IWD ".Network", "Connect") >= 0)
        sd_bus_call_async(bus, NULL, m, on_connected, NULL, 300 * 1000000ULL);
    else
        puts("{\"type\":\"result\",\"ok\":false}");
    sd_bus_message_unref(m);
}

static void run_command(char *line) {
    char *argument = strchr(line, ' ');
    if (argument)
        *argument++ = 0;
    if (!strcmp(line, "password") && argument)
        answer_password(argument);
    else if (!strcmp(line, "cancel"))
        answer_password(NULL);
    else if (!strcmp(line, "connect") && argument)
        connect_network(argument);
    else if (station[0] && (!strcmp(line, "scan") || !strcmp(line, "disconnect")))
        sd_bus_call_method_async(bus, NULL, IWD, station, IWD ".Station", line[0] == 's' ? "Scan" : "Disconnect",
                                 on_change, NULL, "");
}

static int on_input(sd_event_source *source, int fd, uint32_t revents, void *userdata) {
    static char buffer[1024];
    static size_t used;
    ssize_t got = read(fd, buffer + used, sizeof buffer - 1 - used);
    // Панель закрылась.
    if (got <= 0)
        return sd_event_exit(event, 0);
    used += (size_t)got;
    char *end;
    while ((end = memchr(buffer, '\n', used))) {
        *end = 0;
        run_command(buffer);
        used -= (size_t)(end + 1 - buffer);
        memmove(buffer, end + 1, used);
    }
    if (used == sizeof buffer - 1)
        used = 0;
    explicit_bzero(buffer + used, sizeof buffer - used);
    return 0;
}

static void check(int r, const char *what) {
    if (r < 0) {
        fprintf(stderr, "%s: %s\n", what, strerror(-r));
        exit(EXIT_FAILURE);
    }
}

int main(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    check(sd_event_default(&event), "цикл событий");
    check(sd_bus_open_system(&bus), "системная шина D-Bus");
    check(sd_bus_attach_event(bus, event, 0), "D-Bus");
    check(sd_event_add_time(event, &refresh_timer, CLOCK_MONOTONIC, 0, 0, refresh, NULL), "таймер");
    check(sd_event_add_io(event, NULL, STDIN_FILENO, POLLIN, on_input, NULL), "stdin");
    check(sd_bus_add_object_vtable(bus, NULL, AGENT_PATH, IWD ".Agent", agent, NULL), "агент iwd");
    check(sd_bus_add_match(bus, NULL, "type='signal',sender='org.freedesktop.network1'", on_change, NULL), "networkd");
    check(sd_bus_add_match(bus, NULL, "type='signal',sender='" IWD "'", on_change, NULL), "iwd");
    check(sd_bus_add_match(bus, NULL,
                           "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" IWD "'",
                           on_iwd_owner, NULL), "запуск iwd");
    check(sd_event_loop(event), "цикл событий");
}
