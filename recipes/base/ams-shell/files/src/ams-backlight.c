// Яркость экрана для панели. Читает /sys/class/backlight, меняет через logind: он разрешает это тому,
// кто сидит за компьютером, поэтому права root не нужны.
//
// Без аргументов работает вместе с панелью. Пишет в stdout по одному JSON в строке:
//   {"device":"intel_backlight","percent":40}   или null, если менять яркость не у чего
// Читает из stdin команды: set <проценты>, step <на сколько процентов>.
// С аргументом +5 или -5 один раз меняет яркость, так работают клавиши Fn.
#include <dirent.h>
#include <errno.h>
#include <poll.h>

#include <systemd/sd-bus.h>
#include <systemd/sd-device.h>

#include "helper.h"

#define CLASS "/sys/class/backlight"

static sd_bus *bus;
static char device[256];
static unsigned maximum;

static bool read_attribute(const char *name, const char *attribute, char *value, size_t size) {
    char path[512];
    snprintf(path, sizeof path, CLASS "/%s/%s", name, attribute);
    FILE *file = fopen(path, "re");
    if (!file)
        return false;
    bool ok = fgets(value, (int)size, file);
    fclose(file);
    if (ok)
        value[strcspn(value, "\n")] = 0;
    return ok;
}

static unsigned read_number(const char *name, const char *attribute) {
    char value[32];
    return read_attribute(name, attribute, value, sizeof value) ? (unsigned)strtoul(value, NULL, 10) : 0;
}

// Ядро советует firmware, потом platform, потом raw: Documentation/ABI/stable/sysfs-class-backlight.
// На ноутбуке с двумя видеокартами raw бывает у каждой, нужна та, к чьему разъёму подключён экран.
static int rank(const char *name) {
    char value[32];
    if (!read_number(name, "max_brightness") || !read_attribute(name, "type", value, sizeof value))
        return 0;
    if (!strcmp(value, "firmware"))
        return 5;
    if (!strcmp(value, "platform"))
        return 4;
    if (!read_attribute(name, "device/enabled", value, sizeof value))
        return 2;
    return !strcmp(value, "enabled") ? 3 : 1;
}

static void find_device(void) {
    int best = 0;
    device[0] = 0;
    DIR *dir = opendir(CLASS);
    if (!dir)
        return;
    for (struct dirent *entry; (entry = readdir(dir));) {
        if (entry->d_name[0] == '.')
            continue;
        int found = rank(entry->d_name);
        if (found > best || (found && found == best && strcmp(entry->d_name, device) < 0)) {
            best = found;
            copy(device, sizeof device, entry->d_name);
        }
    }
    closedir(dir);
    if (device[0])
        maximum = read_number(device, "max_brightness");
}

static int percent(void) { return (int)((read_number(device, "brightness") * 100ULL + maximum / 2) / maximum); }

static void print_state(void) {
    static char last[256];
    static int last_percent = -1;
    find_device();
    int now = device[0] ? percent() : -2;
    // О каждом изменении ядро сообщает несколько раз.
    if (now == last_percent && !strcmp(last, device))
        return;
    last_percent = now;
    copy(last, sizeof last, device);
    if (!device[0]) {
        puts("null");
        return;
    }
    printf("{\"device\":");
    put_string(device);
    printf(",\"percent\":%d}\n", now);
}

static int on_set(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    const sd_bus_error *problem = sd_bus_message_get_error(m);
    if (problem)
        fprintf(stderr, "яркость %s: %s\n", device, problem->message);
    return 0;
}

// Полностью погасить экран нельзя: вернуть яркость на чёрном экране не получится.
static uint32_t to_raw(int value) {
    value = value < 1 ? 1 : value > 100 ? 100 : value;
    uint32_t raw = (uint32_t)((maximum * (unsigned long long)value + 50) / 100);
    return raw ? raw : 1;
}

static int set_raw(uint32_t raw, sd_bus_message_handler_t done) {
    static const char service[] = "org.freedesktop.login1", path[] = "/org/freedesktop/login1/session/auto",
                      interface[] = "org.freedesktop.login1.Session", method[] = "SetBrightness";
    if (done)
        return sd_bus_call_method_async(bus, NULL, service, path, interface, method, done, NULL, "ssu", "backlight",
                                        device, raw);
    sd_bus_error error = SD_BUS_ERROR_NULL;
    int r = sd_bus_call_method(bus, service, path, interface, method, &error, NULL, "ssu", "backlight", device, raw);
    if (r < 0)
        fprintf(stderr, "яркость %s: %s\n", device, error.message ? error.message : strerror(-r));
    sd_bus_error_free(&error);
    return r;
}

// У некоторых экранов всего около десяти ступеней, и пять процентов округлились бы до нынешней.
static int step(int change) {
    unsigned now = read_number(device, "brightness");
    uint32_t raw = to_raw(percent() + change);
    if (change > 0 && raw <= now)
        raw = now < maximum ? now + 1 : maximum;
    if (change < 0 && raw >= now)
        raw = now > 1 ? now - 1 : 1;
    return raw == now ? 0 : set_raw(raw, NULL);
}

static void run_command(char *line) {
    if (!device[0])
        return;
    if (!strncmp(line, "set ", 4))
        set_raw(to_raw(atoi(line + 4)), on_set);
    else if (!strncmp(line, "step ", 5))
        step(atoi(line + 5));
}

static int on_change(sd_device_monitor *monitor, sd_device *changed, void *userdata) {
    print_state();
    return 0;
}

int main(int argc, char **argv) {
    check(sd_bus_open_system(&bus), "системная шина D-Bus");
    if (argc == 2) {
        find_device();
        // Экрана с яркостью нет, это не ошибка: клавиши есть и на внешней клавиатуре.
        if (!device[0])
            return EXIT_SUCCESS;
        return step(atoi(argv[1])) < 0 ? EXIT_FAILURE : EXIT_SUCCESS;
    }

    sd_event *event;
    sd_device_monitor *monitor;
    setvbuf(stdout, NULL, _IOLBF, 0);
    check(sd_event_default(&event), "цикл событий");
    check(sd_bus_attach_event(bus, event, 0), "D-Bus");
    check(sd_event_add_io(event, NULL, STDIN_FILENO, POLLIN, on_input, run_command), "stdin");
    check(sd_device_monitor_new(&monitor), "udev");
    check(sd_device_monitor_filter_add_match_subsystem_devtype(monitor, "backlight", NULL), "udev");
    check(sd_device_monitor_attach_event(monitor, event), "udev");
    check(sd_device_monitor_start(monitor, on_change, NULL), "udev");
    print_state();
    check(sd_event_loop(event), "цикл событий");
}
