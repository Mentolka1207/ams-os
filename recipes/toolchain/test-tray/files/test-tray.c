// Программа со значком в трее: test-tray <имя> [название значка] [своя папка со значками]
// Без названия значок это ровный зелёный квадрат, после вызова Change фиолетовый.
// Всё, о чём просит панель, печатает в stdout: Activate, SecondaryActivate, Scroll, пункты меню.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <systemd/sd-bus.h>
#include <unistd.h>

static const char *id, *icon = "", *folder = "";
static bool changed, sound = true;
static int mode = 31, revision = 1;
static sd_bus *bus;

#define TRY(call) do { int r_ = (call); if (r_ < 0) return r_; } while (0)
#define ITEM "/StatusNotifierItem", "org.kde.StatusNotifierItem"

static int text(sd_bus *b, const char *path, const char *interface, const char *property, sd_bus_message *reply, void *data, sd_bus_error *error) {
    const char *value = !strcmp(property, "Category") ? "ApplicationStatus"
        : !strcmp(property, "Status") ? changed ? "NeedsAttention" : "Active"
        : !strcmp(property, "IconName") ? icon
        : !strcmp(property, "IconThemePath") ? folder
        : !strcmp(property, "Id") || !strcmp(property, "Title") ? id : "";
    return sd_bus_message_append(reply, "s", value);
}

static int menu_path(sd_bus *b, const char *path, const char *interface, const char *property, sd_bus_message *reply, void *data, sd_bus_error *error) {
    return sd_bus_message_append(reply, "o", "/Menu");
}

static int only_menu(sd_bus *b, const char *path, const char *interface, const char *property, sd_bus_message *reply, void *data, sd_bus_error *error) {
    return sd_bus_message_append(reply, "b", false);
}

static int pixmap(sd_bus *b, const char *path, const char *interface, const char *property, sd_bus_message *reply, void *data, sd_bus_error *error) {
    // Точки в порядке ARGB.
    static unsigned char dots[32 * 32 * 4];
    const unsigned char green[] = {255, 0, 0xaa, 0x55}, violet[] = {255, 0xaa, 0, 0xff};
    for (size_t i = 0; i < sizeof dots; i += 4)
        memcpy(dots + i, changed ? violet : green, 4);
    TRY(sd_bus_message_open_container(reply, 'a', "(iiay)"));
    if (!*icon) {
        TRY(sd_bus_message_open_container(reply, 'r', "iiay"));
        TRY(sd_bus_message_append(reply, "ii", 32, 32));
        TRY(sd_bus_message_append_array(reply, 'y', dots, sizeof dots));
        TRY(sd_bus_message_close_container(reply));
    }
    return sd_bus_message_close_container(reply);
}

static int said(sd_bus_message *m, void *data, sd_bus_error *error) {
    const char *member = sd_bus_message_get_member(m), *way = "";
    int delta = 0;
    if (!strcmp(member, "Scroll")) {
        TRY(sd_bus_message_read(m, "is", &delta, &way));
        printf("%s Scroll %s %s\n", id, delta > 0 ? "+" : "-", way);
    } else {
        printf("%s %s\n", id, member);
    }
    return sd_bus_reply_method_return(m, "");
}

static int change(sd_bus_message *m, void *data, sd_bus_error *error) {
    changed = true;
    TRY(sd_bus_emit_signal(bus, ITEM, "NewIcon", ""));
    TRY(sd_bus_emit_signal(bus, ITEM, "NewStatus", "s", "NeedsAttention"));
    return sd_bus_reply_method_return(m, "");
}

static const sd_bus_vtable item[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_PROPERTY("Category", "s", text, 0, 0),
    SD_BUS_PROPERTY("Id", "s", text, 0, 0),
    SD_BUS_PROPERTY("Title", "s", text, 0, 0),
    SD_BUS_PROPERTY("Status", "s", text, 0, 0),
    SD_BUS_PROPERTY("IconName", "s", text, 0, 0),
    SD_BUS_PROPERTY("IconThemePath", "s", text, 0, 0),
    SD_BUS_PROPERTY("IconPixmap", "a(iiay)", pixmap, 0, 0),
    SD_BUS_PROPERTY("Menu", "o", menu_path, 0, 0),
    SD_BUS_PROPERTY("ItemIsMenu", "b", only_menu, 0, 0),
    SD_BUS_METHOD("Activate", "ii", "", said, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("SecondaryActivate", "ii", "", said, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Scroll", "is", "", said, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Change", "", "", change, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_SIGNAL("NewIcon", "", 0),
    SD_BUS_SIGNAL("NewStatus", "s", 0),
    SD_BUS_VTABLE_END
};

// Меню: у каждого пункта номер, номер родителя, текст и особенность.
static const struct { int id, parent; const char *label, *kind; } entries[] = {
    {1, 0, "_Открыть", ""}, {2, 0, "", "separator"}, {3, 0, "Режим", "submenu"}, {31, 3, "Тихий", "radio"}, {32, 3, "Громкий", "radio"},
    {4, 0, "Звук", "checkmark"}, {5, 0, "Недоступно", "disabled"}, {6, 0, "Выйти", ""},
};

static int property(sd_bus_message *reply, const char *name, const char *type, ...) {
    va_list values;
    va_start(values, type);
    int r = sd_bus_message_open_container(reply, 'e', "sv");
    if (r >= 0) r = sd_bus_message_append(reply, "s", name);
    if (r >= 0) r = sd_bus_message_open_container(reply, 'v', type);
    if (r >= 0) r = sd_bus_message_appendv(reply, type, values);
    if (r >= 0) r = sd_bus_message_close_container(reply);
    if (r >= 0) r = sd_bus_message_close_container(reply);
    va_end(values);
    return r;
}

static int layout(sd_bus_message *reply, int which, int depth) {
    TRY(sd_bus_message_open_container(reply, 'r', "ia{sv}av"));
    TRY(sd_bus_message_append(reply, "i", which));
    TRY(sd_bus_message_open_container(reply, 'a', "{sv}"));
    if (which == 0)
        TRY(property(reply, "children-display", "s", "submenu"));
    for (size_t i = 0; i < sizeof entries / sizeof *entries; i++) {
        if (entries[i].id != which)
            continue;
        const char *kind = entries[i].kind;
        if (!strcmp(kind, "separator"))
            TRY(property(reply, "type", "s", "separator"));
        else
            TRY(property(reply, "label", "s", entries[i].label));
        if (!strcmp(kind, "submenu"))
            TRY(property(reply, "children-display", "s", "submenu"));
        if (!strcmp(kind, "disabled"))
            TRY(property(reply, "enabled", "b", false));
        if (!strcmp(kind, "radio") || !strcmp(kind, "checkmark")) {
            TRY(property(reply, "toggle-type", "s", kind));
            TRY(property(reply, "toggle-state", "i", !strcmp(kind, "radio") ? which == mode : sound));
        }
    }
    TRY(sd_bus_message_close_container(reply));
    TRY(sd_bus_message_open_container(reply, 'a', "v"));
    for (size_t i = 0; depth != 0 && i < sizeof entries / sizeof *entries; i++) {
        if (entries[i].parent != which)
            continue;
        TRY(sd_bus_message_open_container(reply, 'v', "(ia{sv}av)"));
        TRY(layout(reply, entries[i].id, depth - 1));
        TRY(sd_bus_message_close_container(reply));
    }
    TRY(sd_bus_message_close_container(reply));
    return sd_bus_message_close_container(reply);
}

static int get_layout(sd_bus_message *m, void *data, sd_bus_error *error) {
    int parent, depth;
    TRY(sd_bus_message_read(m, "ii", &parent, &depth));
    __attribute__((cleanup(sd_bus_message_unrefp))) sd_bus_message *reply = nullptr;
    TRY(sd_bus_message_new_method_return(m, &reply));
    TRY(sd_bus_message_append(reply, "u", revision));
    TRY(layout(reply, parent, depth));
    return sd_bus_send(nullptr, reply, nullptr);
}

static int about_to_show(sd_bus_message *m, void *data, sd_bus_error *error) {
    return sd_bus_reply_method_return(m, "b", false);
}

static int event(sd_bus_message *m, void *data, sd_bus_error *error) {
    int which;
    const char *what;
    TRY(sd_bus_message_read(m, "is", &which, &what));
    if (strcmp(what, "clicked"))
        return sd_bus_reply_method_return(m, "");
    printf("%s menu %d\n", id, which);
    if (which == 6)
        exit(0);
    if (which == 31 || which == 32)
        mode = which;
    if (which == 4)
        sound = !sound;
    TRY(sd_bus_emit_signal(bus, "/Menu", "com.canonical.dbusmenu", "LayoutUpdated", "ui", ++revision, 0));
    return sd_bus_reply_method_return(m, "");
}

static int version(sd_bus *b, const char *path, const char *interface, const char *property, sd_bus_message *reply, void *data, sd_bus_error *error) {
    return sd_bus_message_append(reply, "u", 3);
}

static const sd_bus_vtable menu[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_PROPERTY("Version", "u", version, 0, 0),
    SD_BUS_METHOD("GetLayout", "iias", "u(ia{sv}av)", get_layout, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("AboutToShow", "i", "b", about_to_show, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("Event", "isvu", "", event, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_SIGNAL("LayoutUpdated", "ui", 0),
    SD_BUS_VTABLE_END
};

static int run(void) {
    char name[64];
    snprintf(name, sizeof name, "org.kde.StatusNotifierItem-%d-1", getpid());
    TRY(sd_bus_open_user(&bus));
    TRY(sd_bus_add_object_vtable(bus, nullptr, ITEM, item, nullptr));
    TRY(sd_bus_add_object_vtable(bus, nullptr, "/Menu", "com.canonical.dbusmenu", menu, nullptr));
    TRY(sd_bus_request_name(bus, name, 0));
    TRY(sd_bus_call_method(bus, "org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher",
        "RegisterStatusNotifierItem", nullptr, nullptr, "s", name));
    printf("%s готов\n", id);
    for (;;) {
        int r = sd_bus_process(bus, nullptr);
        if (r == 0)
            r = sd_bus_wait(bus, UINT64_MAX);
        if (r < 0)
            return r;
    }
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    id = argc > 1 ? argv[1] : "test-tray";
    if (argc > 2)
        icon = argv[2];
    if (argc > 3)
        folder = argv[3];
    int r = run();
    fprintf(stderr, "test-tray: %s\n", strerror(-r));
    return 1;
}
