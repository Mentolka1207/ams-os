// Bluetooth для панели: адаптер, устройства рядом и сопряжение через BlueZ.
// В Quickshell есть свой Quickshell.Bluetooth, но он не умеет спрашивать код сопряжения, не говорит,
// чем кончилось подключение, и не находит bluetoothd, если тот запустился позже панели.
//
// Пишет в stdout по одному JSON в строке:
//   {"type":"state","adapter":null|{...}}                     адаптер и список устройств
//   {"type":"ask","kind":"confirm|pin|passkey|authorize","device":"...","code":"123456"}
//                                                             BlueZ ждёт ответа человека
//   {"type":"show","device":"...","code":"123456"}            этот код надо набрать на устройстве
//   {"type":"cancelled"}                                      вопрос или код больше не нужны
//   {"type":"result","action":"pair|connect|...","device":"...","error":""}   имя ошибки D-Bus или пусто
// Читает из stdin команды: scan on|off, power on|off, pair|connect|disconnect|forget <путь устройства>,
// answer <код> (для confirm и authorize сам код не важен), cancel.
#include <dirent.h>
#include <poll.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-device.h>

#include "helper.h"

#define BLUEZ "org.bluez"
#define AGENT_PATH "/org/ams/shell/bluetooth"
#define MAX_DEVICES 64

struct device {
    char path[128], adapter[128], address[24], name[256], icon[64];
    bool has_name, paired, connected;
    int battery;  // -1, если неизвестен
};

struct adapter {
    char path[128], name[256];
    bool powered, discovering;
};

static sd_event *event;
static sd_bus *bus;
static sd_event_source *refresh_timer;
static struct device devices[MAX_DEVICES];
static size_t device_count;
static struct adapter adapter;
static bool agent_registered, scan_wanted, scanning;
// Вопрос BlueZ, на который человек ещё не ответил, и устройство, которое он сам решил подключить.
static sd_bus_message *question;
static char question_kind[16], pairing[128];

static const char *device_name(const char *path) {
    for (size_t i = 0; i < device_count; i++)
        if (!strcmp(devices[i].path, path))
            return devices[i].name;
    return "";
}

static void read_property(const char *interface, const char *key, const char *text, int64_t number,
                          struct adapter *a, struct device *d) {
    if (!strcmp(interface, BLUEZ ".Adapter1")) {
        if (!strcmp(key, "Alias")) copy(a->name, sizeof a->name, text);
        if (!strcmp(key, "Powered")) a->powered = number;
        if (!strcmp(key, "Discovering")) a->discovering = number;
    } else if (!strcmp(interface, BLUEZ ".Device1")) {
        if (!strcmp(key, "Adapter")) copy(d->adapter, sizeof d->adapter, text);
        if (!strcmp(key, "Address")) copy(d->address, sizeof d->address, text);
        // Alias есть всегда, без имени в нём адрес. Name есть, только если устройство назвалось.
        if (!strcmp(key, "Alias")) copy(d->name, sizeof d->name, text);
        if (!strcmp(key, "Name")) d->has_name = true;
        if (!strcmp(key, "Icon")) copy(d->icon, sizeof d->icon, text);
        if (!strcmp(key, "Paired")) d->paired = number;
        if (!strcmp(key, "Connected")) d->connected = number;
    } else if (!strcmp(interface, BLUEZ ".Battery1") && !strcmp(key, "Percentage"))
        d->battery = (int)number;
}

static int read_properties(sd_bus_message *m, const char *interface, struct adapter *a, struct device *d) {
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    while (r >= 0 && (r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key, *contents, *text = NULL;
        int64_t number = 0;
        char type;
        if ((r = sd_bus_message_read(m, "s", &key)) < 0 || (r = sd_bus_message_peek_type(m, &type, &contents)) < 0)
            return r;
        if (!strcmp(contents, "s") || !strcmp(contents, "o"))
            r = sd_bus_message_read(m, "v", contents, &text);
        else if (!strcmp(contents, "b")) {
            int value = 0;
            r = sd_bus_message_read(m, "v", contents, &value);
            number = value;
        } else if (!strcmp(contents, "y")) {
            uint8_t value = 0;
            r = sd_bus_message_read(m, "v", contents, &value);
            number = value;
        } else
            r = sd_bus_message_skip(m, "v");
        if (r < 0)
            return r;
        read_property(interface, key, text, number, a, d);
        if ((r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    return r < 0 ? r : sd_bus_message_exit_container(m);
}

// Адаптеров бывает несколько, панель работает с первым по номеру.
static int read_objects(sd_bus_message *m) {
    device_count = 0;
    memset(&adapter, 0, sizeof adapter);
    int r = sd_bus_message_enter_container(m, 'a', "{oa{sa{sv}}}");
    while (r >= 0 && (r = sd_bus_message_enter_container(m, 'e', "oa{sa{sv}}")) > 0) {
        const char *path;
        struct adapter a = {0};
        struct device d = {.battery = -1};
        bool is_adapter = false, is_device = false;
        if ((r = sd_bus_message_read(m, "o", &path)) < 0 ||
            (r = sd_bus_message_enter_container(m, 'a', "{sa{sv}}")) < 0)
            return r;
        while ((r = sd_bus_message_enter_container(m, 'e', "sa{sv}")) > 0) {
            const char *interface;
            if ((r = sd_bus_message_read(m, "s", &interface)) < 0)
                return r;
            is_adapter |= !strcmp(interface, BLUEZ ".Adapter1");
            is_device |= !strcmp(interface, BLUEZ ".Device1");
            if ((r = read_properties(m, interface, &a, &d)) < 0 || (r = sd_bus_message_exit_container(m)) < 0)
                return r;
        }
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0 || (r = sd_bus_message_exit_container(m)) < 0)
            return r;
        if (is_adapter && (!adapter.path[0] || strcmp(path, adapter.path) < 0)) {
            copy(a.path, sizeof a.path, path);
            adapter = a;
        }
        // Незнакомые без имени это чаще всего чужие датчики и телефоны, выбрать среди них нельзя.
        if (is_device && (d.paired || d.connected || d.has_name)) {
            copy(d.path, sizeof d.path, path);
            // Место в списке нужнее знакомым устройствам, чем чужим рядом.
            size_t place = device_count;
            if (device_count == MAX_DEVICES)
                for (size_t i = 0; d.paired && i < MAX_DEVICES; i++)
                    if (!devices[i].paired)
                        place = i;
            if (place < MAX_DEVICES) {
                devices[place] = d;
                if (place == device_count)
                    device_count++;
            }
        }
    }
    return r;
}

// Клавиша «в самолёте» или выключатель на корпусе: BlueZ в таком состоянии адаптер не включит.
static bool blocked(void) {
    const char *root = "/sys/class/rfkill";
    bool found = false;
    DIR *dir = opendir(root);
    if (!dir)
        return false;
    for (struct dirent *entry; !found && (entry = readdir(dir));) {
        char path[320], type[32] = "";
        int state = 1;
        if (entry->d_name[0] == '.')
            continue;
        snprintf(path, sizeof path, "%s/%s/type", root, entry->d_name);
        FILE *file = fopen(path, "re");
        if (file) {
            if (fscanf(file, "%31s", type) != 1)
                type[0] = 0;
            fclose(file);
        }
        if (strcmp(type, "bluetooth"))
            continue;
        // 0 и 2 выключен программно или выключателем, 1 работает.
        snprintf(path, sizeof path, "%s/%s/state", root, entry->d_name);
        if ((file = fopen(path, "re"))) {
            if (fscanf(file, "%d", &state) != 1)
                state = 1;
            fclose(file);
        }
        found = state != 1;
    }
    closedir(dir);
    return found;
}

static void write_state(void) {
    if (!adapter.path[0]) {
        puts("{\"type\":\"state\",\"adapter\":null}");
        return;
    }
    printf("{\"type\":\"state\",\"adapter\":{\"name\":");
    put_string(adapter.name);
    printf(",\"powered\":%s,\"blocked\":%s,\"scanning\":%s,\"devices\":[", adapter.powered ? "true" : "false",
           !adapter.powered && blocked() ? "true" : "false", adapter.discovering ? "true" : "false");
    bool first = true;
    for (size_t i = 0; i < device_count; i++) {
        struct device *d = &devices[i];
        if (strcmp(d->adapter, adapter.path))
            continue;
        printf("%s{\"path\":", first ? "" : ",");
        put_string(d->path);
        printf(",\"address\":");
        put_string(d->address);
        printf(",\"name\":");
        put_string(d->name);
        printf(",\"icon\":");
        put_string(d->icon);
        printf(",\"paired\":%s,\"connected\":%s,\"battery\":", d->paired ? "true" : "false",
               d->connected ? "true" : "false");
        if (d->battery < 0)
            printf("null}");
        else
            printf("%d}", d->battery);
        first = false;
    }
    puts("]}}");
}

// При поиске BlueZ сообщает о каждом скачке сигнала. Пиши мы и тогда, панель строила бы список заново
// по пять раз в секунду, и щелчок по строке терялся бы.
static void print_state(void) {
    static char *last;
    char *state = NULL;
    size_t size = 0;
    FILE *output = stdout, *memory = open_memstream(&state, &size);
    if (!memory)
        return;
    stdout = memory;
    write_state();
    stdout = output;
    if (fclose(memory) || (last && !strcmp(last, state))) {
        free(state);
        return;
    }
    fputs(state, stdout);
    free(last);
    last = state;
}

static int on_agent_registered(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const sd_bus_error *problem = sd_bus_message_get_error(m);
    if (problem) {
        fprintf(stderr, "агент: %s\n", problem->message);
        agent_registered = false;
    }
    return 0;
}

static int on_scan(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const sd_bus_error *problem = sd_bus_message_get_error(m);
    if (problem) {
        fprintf(stderr, "поиск: %s\n", problem->message);
        scanning = false;
    }
    return 0;
}

// Поиск идёт, только пока открыто окно Bluetooth: он сажает батарею и мешает звуку в наушниках.
static void update_scan(void) {
    bool want = scan_wanted && adapter.powered && !pairing[0];
    if (want == scanning || !adapter.path[0])
        return;
    scanning = want;
    sd_bus_call_method_async(bus, NULL, BLUEZ, adapter.path, BLUEZ ".Adapter1",
                             want ? "StartDiscovery" : "StopDiscovery", on_scan, NULL, "");
}

static int refresh(sd_event_source *source, uint64_t usec, void *userdata) {
    sd_bus_message *m = NULL, *reply = NULL;
    char before[sizeof adapter.path];
    copy(before, sizeof before, adapter.path);
    // Без автозапуска: bluetoothd включает udev, когда находит адаптер.
    int r = sd_bus_message_new_method_call(bus, &m, BLUEZ, "/", "org.freedesktop.DBus.ObjectManager",
                                           "GetManagedObjects");
    if (r >= 0)
        r = sd_bus_message_set_auto_start(m, false);
    if (r >= 0)
        r = sd_bus_call(bus, m, 5 * 1000000, NULL, &reply);
    if (r < 0 || read_objects(reply) < 0) {
        adapter.path[0] = 0;
        device_count = 0;
    }
    sd_bus_message_unref(m);
    sd_bus_message_unref(reply);
    if (!adapter.powered || strcmp(before, adapter.path))
        scanning = false;
    if (adapter.path[0] && !agent_registered) {
        agent_registered = true;
        // Агентом по умолчанию не становимся: на просьбы чужих устройств BlueZ тогда отвечает отказом сам.
        sd_bus_call_method_async(bus, NULL, BLUEZ, "/org/bluez", BLUEZ ".AgentManager1", "RegisterAgent",
                                 on_agent_registered, NULL, "os", AGENT_PATH, "KeyboardDisplay");
    }
    update_scan();
    print_state();
    return 0;
}

// При поиске сигналы идут непрерывно, поэтому перечитываем не чаще пяти раз в секунду.
static void refresh_soon(void) {
    int enabled = SD_EVENT_OFF;
    uint64_t now;
    sd_event_source_get_enabled(refresh_timer, &enabled);
    if (enabled != SD_EVENT_OFF)
        return;
    sd_event_now(event, CLOCK_MONOTONIC, &now);
    sd_event_source_set_time(refresh_timer, now + 200000);
    sd_event_source_set_enabled(refresh_timer, SD_EVENT_ONESHOT);
}

static int on_change(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    refresh_soon();
    return 0;
}

// BlueZ молчит, если режим «в самолёте» меняется при выключенном адаптере, поэтому слушаем и ядро.
static int on_rfkill(sd_device_monitor *monitor, sd_device *changed, void *userdata) {
    refresh_soon();
    return 0;
}

static void drop_question(void) {
    question = sd_bus_message_unref(question);
    question_kind[0] = 0;
}

static int on_owner(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    agent_registered = scanning = false;
    pairing[0] = 0;
    drop_question();
    puts("{\"type\":\"cancelled\"}");
    return on_change(m, userdata, error);
}

static void answer(const char *text) {
    if (!question)
        return;
    int r;
    if (!text)
        r = sd_bus_reply_method_errorf(question, BLUEZ ".Error.Canceled", "Отменено");
    else if (!strcmp(question_kind, "pin"))
        r = sd_bus_reply_method_return(question, "s", text);
    else if (!strcmp(question_kind, "passkey"))
        r = sd_bus_reply_method_return(question, "u", (uint32_t)strtoul(text, NULL, 10));
    else
        r = sd_bus_reply_method_return(question, NULL);
    if (r < 0)
        fprintf(stderr, "ответ: %s\n", strerror(-r));
    drop_question();
}

// Отвечаем только про устройство, которое человек сам выбрал в панели.
static bool expected(const char *path) { return pairing[0] && !strcmp(path, pairing); }

static int refuse(sd_bus_message *m) { return sd_bus_reply_method_errorf(m, BLUEZ ".Error.Rejected", "Отказано"); }

static int ask(sd_bus_message *m, const char *kind, const char *path, const char *code) {
    if (!expected(path))
        return refuse(m);
    answer(NULL);
    question = sd_bus_message_ref(m);
    copy(question_kind, sizeof question_kind, kind);
    printf("{\"type\":\"ask\",\"kind\":\"%s\",\"device\":", kind);
    put_string(device_name(path));
    printf(",\"code\":\"%s\"}\n", code);
    return 1;
}

static int show(sd_bus_message *m, const char *path, const char *code) {
    if (!expected(path))
        return refuse(m);
    printf("{\"type\":\"show\",\"device\":");
    put_string(device_name(path));
    printf(",\"code\":");
    put_string(code);
    puts("}");
    return sd_bus_reply_method_return(m, NULL);
}

static int agent_request(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path, *member = sd_bus_message_get_member(m);
    int r = sd_bus_message_read(m, "o", &path);
    if (r < 0)
        return r;
    return ask(m, !strcmp(member, "RequestPinCode") ? "pin" : !strcmp(member, "RequestPasskey") ? "passkey" : "authorize",
               path, "");
}

static int agent_confirm(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path;
    uint32_t passkey;
    char code[16];
    int r = sd_bus_message_read(m, "ou", &path, &passkey);
    if (r < 0)
        return r;
    snprintf(code, sizeof code, "%06u", passkey);
    return ask(m, "confirm", path, code);
}

static int agent_show_pin(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path, *code;
    int r = sd_bus_message_read(m, "os", &path, &code);
    return r < 0 ? r : show(m, path, code);
}

static int agent_show_passkey(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path;
    uint32_t passkey;
    uint16_t entered;
    char code[16];
    int r = sd_bus_message_read(m, "ouq", &path, &passkey, &entered);
    if (r < 0)
        return r;
    snprintf(code, sizeof code, "%06u", passkey);
    return show(m, path, code);
}

static int agent_service(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const char *path, *uuid;
    int r = sd_bus_message_read(m, "os", &path, &uuid);
    if (r < 0)
        return r;
    return expected(path) ? sd_bus_reply_method_return(m, NULL) : refuse(m);
}

static int agent_cancel(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    drop_question();
    puts("{\"type\":\"cancelled\"}");
    return sd_bus_reply_method_return(m, NULL);
}

static int agent_release(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    agent_registered = false;
    return sd_bus_reply_method_return(m, NULL);
}

static const sd_bus_vtable agent[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("RequestPinCode", "o", "s", agent_request, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestPasskey", "o", "u", agent_request, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestAuthorization", "o", "", agent_request, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RequestConfirmation", "ou", "", agent_confirm, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("DisplayPinCode", "os", "", agent_show_pin, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("DisplayPasskey", "ouq", "", agent_show_passkey, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("AuthorizeService", "os", "", agent_service, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Cancel", "", "", agent_cancel, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Release", "", "", agent_release, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_VTABLE_END,
};

struct action {
    const char *name;
    char path[128];
};

static void print_result(const struct action *action, const char *error) {
    printf("{\"type\":\"result\",\"action\":\"%s\",\"device\":", action->name);
    put_string(device_name(action->path));
    printf(",\"error\":");
    put_string(error);
    puts("}");
}

static void set_flag(const char *path, const char *interface, const char *name, bool value,
                     sd_bus_message_handler_t done) {
    sd_bus_call_method_async(bus, NULL, BLUEZ, path, "org.freedesktop.DBus.Properties", "Set", done, NULL, "ssv",
                             interface, name, "b", (int)value);
}

static void start(const char *name, const char *path);

static int on_done(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    struct action *action = userdata;
    const sd_bus_error *problem = sd_bus_message_get_error(m);
    if (problem)
        fprintf(stderr, "%s %s: %s: %s\n", action->name, action->path, problem->name, problem->message);
    bool pair = !strcmp(action->name, "pair");
    if (pair) {
        pairing[0] = 0;
        drop_question();
        puts("{\"type\":\"cancelled\"}");
    }
    print_result(action, problem ? problem->name : "");
    if (pair && !problem) {
        // Доверенное устройство потом подключается само, без вопросов.
        set_flag(action->path, BLUEZ ".Device1", "Trusted", true, NULL);
        start("connect", action->path);
    }
    free(action);
    refresh_soon();
    return 0;
}

static void start(const char *name, const char *path) {
    static const struct { const char *name, *method; } methods[] = {
        {"pair", "Pair"}, {"connect", "Connect"}, {"disconnect", "Disconnect"}, {"forget", "RemoveDevice"}};
    const char *method = NULL;
    for (size_t i = 0; i < sizeof methods / sizeof *methods; i++)
        if (!strcmp(name, methods[i].name)) {
            name = methods[i].name;
            method = methods[i].method;
        }
    if (!method || !adapter.path[0] || !sd_bus_object_path_is_valid(path))
        return;
    bool pair = !strcmp(name, "pair"), forget = !strcmp(name, "forget");
    if (pair && pairing[0])
        return;
    struct action *action = calloc(1, sizeof *action);
    if (!action)
        return;
    action->name = name;
    copy(action->path, sizeof action->path, path);
    if (pair) {
        copy(pairing, sizeof pairing, path);
        update_scan();
    }

    sd_bus_message *m = NULL;
    int r = sd_bus_message_new_method_call(bus, &m, BLUEZ, forget ? adapter.path : path,
                                           forget ? BLUEZ ".Adapter1" : BLUEZ ".Device1", method);
    if (r >= 0 && forget)
        r = sd_bus_message_append(m, "o", path);
    // Человек сверяет код дольше, чем обычные 25 секунд ожидания.
    if (r >= 0)
        r = sd_bus_call_async(bus, NULL, m, on_done, action, 120 * 1000000ULL);
    sd_bus_message_unref(m);
    if (r < 0) {
        if (pair)
            pairing[0] = 0;
        print_result(action, BLUEZ ".Error.Failed");
        free(action);
    }
}

static int on_power(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const sd_bus_error *problem = sd_bus_message_get_error(m);
    struct action action = {.name = "power"};
    if (problem) {
        fprintf(stderr, "питание: %s\n", problem->message);
        print_result(&action, problem->name);
    }
    refresh_soon();
    return 0;
}

static void cancel(void) {
    if (question)
        answer(NULL);
    else if (pairing[0])
        sd_bus_call_method_async(bus, NULL, BLUEZ, pairing, BLUEZ ".Device1", "CancelPairing", NULL, NULL, "");
}

static void run_command(char *line) {
    char *argument = strchr(line, ' ');
    if (argument)
        *argument++ = 0;
    if (!strcmp(line, "cancel"))
        cancel();
    else if (!strcmp(line, "answer"))
        answer(argument ? argument : "");
    else if (!strcmp(line, "scan") && argument) {
        scan_wanted = !strcmp(argument, "on");
        update_scan();
    } else if (!strcmp(line, "power") && argument && adapter.path[0])
        set_flag(adapter.path, BLUEZ ".Adapter1", "Powered", !strcmp(argument, "on"), on_power);
    else if (argument)
        start(line, argument);
}

int main(void) {
    sd_device_monitor *monitor;
    setvbuf(stdout, NULL, _IOLBF, 0);
    check(sd_event_default(&event), "цикл событий");
    check(sd_bus_open_system(&bus), "системная шина D-Bus");
    check(sd_bus_attach_event(bus, event, 0), "D-Bus");
    check(sd_event_add_time(event, &refresh_timer, CLOCK_MONOTONIC, 0, 0, refresh, NULL), "таймер");
    check(sd_event_add_io(event, NULL, STDIN_FILENO, POLLIN, on_input, run_command), "stdin");
    check(sd_bus_add_object_vtable(bus, NULL, AGENT_PATH, BLUEZ ".Agent1", agent, NULL), "агент BlueZ");
    check(sd_bus_add_match(bus, NULL, "type='signal',sender='" BLUEZ "'", on_change, NULL), "BlueZ");
    check(sd_bus_add_match(bus, NULL,
                           "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" BLUEZ "'",
                           on_owner, NULL), "запуск BlueZ");
    check(sd_device_monitor_new(&monitor), "udev");
    check(sd_device_monitor_filter_add_match_subsystem_devtype(monitor, "rfkill", NULL), "udev");
    check(sd_device_monitor_attach_event(monitor, event), "udev");
    check(sd_device_monitor_start(monitor, on_rfkill, NULL), "udev");
    check(sd_event_loop(event), "цикл событий");
}
