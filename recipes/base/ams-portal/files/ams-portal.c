// Помощник xdg-desktop-portal: программы в песочнице просят через него то, чего сами не могут.
// Окна (выбор файла, выбор программы, вопрос о разрешении) показывает /usr/lib/ams-desktop/ams-desktop portal:
// просьба уходит ему в stdin как JSON, ответ приходит из stdout. Описания интерфейсов лежат в пакете xdg-desktop-portal.
//   FileChooser   открыть и сохранить файл, выбрать папку
//   AppChooser    чем открыть файл
//   Access        разрешить ли программе камеру и подобное
//   Settings      светлая или тёмная тема и цвет выделения, как в теме AMS
//   Notification  уведомления, их показывает панель
#include <gio/gdesktopappinfo.h>
#include <gio/gio.h>
#include <json-glib/json-glib.h>
#include <stdio.h>
#include <string.h>

#define NAME "org.freedesktop.impl.portal.desktop.ams"
#define PATH "/org/freedesktop/portal/desktop"
#define PORTAL "org.freedesktop.impl.portal."
#define WINDOW "/usr/lib/ams-desktop/ams-desktop"
#define APPEARANCE "org.freedesktop.appearance"

enum { DONE, CANCELLED, FAILED };

static const char interfaces[] =
    "<node>"
    "<interface name='" PORTAL "FileChooser'>"
    "<method name='OpenFile'><arg type='o' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/>"
    "<arg type='a{sv}' direction='in'/><arg type='u' direction='out'/><arg type='a{sv}' direction='out'/></method>"
    "<method name='SaveFile'><arg type='o' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/>"
    "<arg type='a{sv}' direction='in'/><arg type='u' direction='out'/><arg type='a{sv}' direction='out'/></method>"
    "<method name='SaveFiles'><arg type='o' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/>"
    "<arg type='a{sv}' direction='in'/><arg type='u' direction='out'/><arg type='a{sv}' direction='out'/></method>"
    "</interface>"
    "<interface name='" PORTAL "AppChooser'>"
    "<method name='ChooseApplication'><arg type='o' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='as' direction='in'/>"
    "<arg type='a{sv}' direction='in'/><arg type='u' direction='out'/><arg type='a{sv}' direction='out'/></method>"
    "<method name='UpdateChoices'><arg type='o' direction='in'/><arg type='as' direction='in'/></method>"
    "</interface>"
    "<interface name='" PORTAL "Access'>"
    "<method name='AccessDialog'><arg type='o' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/>"
    "<arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='a{sv}' direction='in'/><arg type='u' direction='out'/><arg type='a{sv}' direction='out'/></method>"
    "</interface>"
    "<interface name='" PORTAL "Settings'>"
    "<method name='ReadAll'><arg type='as' direction='in'/><arg type='a{sa{sv}}' direction='out'/></method>"
    "<method name='Read'><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='out'/></method>"
    "<signal name='SettingChanged'><arg type='s'/><arg type='s'/><arg type='v'/></signal>"
    "<property name='version' type='u' access='read'/>"
    "</interface>"
    "<interface name='" PORTAL "Notification'>"
    "<method name='AddNotification'><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='a{sv}' direction='in'/></method>"
    "<method name='RemoveNotification'><arg type='s' direction='in'/><arg type='s' direction='in'/></method>"
    "<signal name='ActionInvoked'><arg type='s'/><arg type='s'/><arg type='s'/><arg type='av'/></signal>"
    "<property name='SupportedOptions' type='a{sv}' access='read'/>"
    "<property name='version' type='u' access='read'/>"
    "</interface>"
    "<interface name='" PORTAL "Request'><method name='Close'/></interface>"
    "</node>";

static GDBusNodeInfo *node;
static GDBusConnection *bus;

// Название программы для человека. Имя без файла .desktop показывается как есть.
static char *app_name(const char *id) {
    if (!id || !*id)
        return g_strdup("");
    g_autofree char *file = g_strconcat(id, ".desktop", NULL);
    g_autoptr(GDesktopAppInfo) app = g_desktop_app_info_new(file);
    return g_strdup(app ? g_app_info_get_display_name(G_APP_INFO(app)) : id);
}

// Просьба, которая ждёт ответа человека. Пока она открыта, на шине есть объект с методом Close.

typedef struct {
    GDBusMethodInvocation *invocation;
    GSubprocess *window;
    guint object;
    GVariant *filters, *filter;  // весь список и тот, что стоял сначала: в списке его может не быть
} Request;

static void answer(Request *request, guint response, GVariant *results) {
    if (request->invocation)
        g_dbus_method_invocation_return_value(g_steal_pointer(&request->invocation), g_variant_new("(u@a{sv})", response, results));
}

static GVariant *nothing(void) {
    return g_variant_new_array(G_VARIANT_TYPE("{sv}"), NULL, 0);
}

static void request_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                         GDBusMethodInvocation *invocation, gpointer data) {
    Request *request = data;
    // Программа передумала. Ответ придёт из on_answer, когда окно закроется.
    g_subprocess_force_exit(request->window);
    g_dbus_method_invocation_return_value(invocation, NULL);
}

static const GDBusInterfaceVTable request_table = {.method_call = request_call};

static const char *text_of(JsonObject *object, const char *name) {
    return json_object_get_string_member_with_default(object, name, NULL);
}

// Ответ окна: {"uris": [], "filter": номер, "choices": [["имя", "значение"]], "app": "имя"}. Пустой значит отказ.
static GVariant *results_of(JsonObject *object, GVariant *filters, GVariant *first) {
    GVariantBuilder results;
    g_variant_builder_init(&results, G_VARIANT_TYPE_VARDICT);
    if (json_object_has_member(object, "uris")) {
        JsonArray *uris = json_object_get_array_member(object, "uris");
        GVariantBuilder list;
        g_variant_builder_init(&list, G_VARIANT_TYPE_STRING_ARRAY);
        for (guint i = 0; i < json_array_get_length(uris); i++)
            g_variant_builder_add(&list, "s", json_array_get_string_element(uris, i));
        g_variant_builder_add(&results, "{sv}", "uris", g_variant_builder_end(&list));
        g_variant_builder_add(&results, "{sv}", "writable", g_variant_new_boolean(TRUE));
    }
    gint64 filter = json_object_get_int_member_with_default(object, "filter", -1);
    gsize count = filters ? g_variant_n_children(filters) : 0;
    if (filter >= 0 && (gsize)filter < count) {
        g_autoptr(GVariant) chosen = g_variant_get_child_value(filters, filter);
        g_variant_builder_add(&results, "{sv}", "current_filter", chosen);
    } else if (first && (gsize)filter == count)
        g_variant_builder_add(&results, "{sv}", "current_filter", first);
    if (json_object_has_member(object, "choices")) {
        JsonArray *choices = json_object_get_array_member(object, "choices");
        GVariantBuilder list;
        g_variant_builder_init(&list, G_VARIANT_TYPE("a(ss)"));
        for (guint i = 0; i < json_array_get_length(choices); i++) {
            JsonArray *pair = json_array_get_array_element(choices, i);
            g_variant_builder_add(&list, "(ss)", json_array_get_string_element(pair, 0), json_array_get_string_element(pair, 1));
        }
        g_variant_builder_add(&results, "{sv}", "choices", g_variant_builder_end(&list));
    }
    if (text_of(object, "app"))
        g_variant_builder_add(&results, "{sv}", "choice", g_variant_new_string(text_of(object, "app")));
    return g_variant_builder_end(&results);
}

static void on_answer(GObject *source, GAsyncResult *result, gpointer data) {
    Request *request = data;
    g_autofree char *text = NULL;
    g_autoptr(GError) error = NULL;
    g_autoptr(JsonParser) parser = json_parser_new();
    if (!g_subprocess_communicate_utf8_finish(request->window, result, &text, NULL, &error)) {
        g_printerr("окно: %s\n", error->message);
        answer(request, FAILED, nothing());
    } else if (!text || !*g_strstrip(text))
        answer(request, g_subprocess_get_if_exited(request->window) && g_subprocess_get_exit_status(request->window) ? FAILED : CANCELLED, nothing());
    else if (!json_parser_load_from_data(parser, text, -1, &error) || !JSON_NODE_HOLDS_OBJECT(json_parser_get_root(parser))) {
        g_printerr("ответ окна не разобрать: %s\n", text);
        answer(request, FAILED, nothing());
    } else
        answer(request, DONE, results_of(json_node_get_object(json_parser_get_root(parser)), request->filters, request->filter));
    if (request->object)
        g_dbus_connection_unregister_object(bus, request->object);
    g_clear_pointer(&request->filters, g_variant_unref);
    g_clear_pointer(&request->filter, g_variant_unref);
    g_object_unref(request->window);
    g_free(request);
}

// Показывает окно. fields это пары имя и текст, options целиком уходят окну как есть.
static void show(GDBusMethodInvocation *invocation, const char *handle, const char *mode, const char *app, GVariant *options, const char *const *fields,
                 const char *const *apps) {
    g_autoptr(JsonObject) object = json_object_new();
    g_autofree char *name = app_name(app);
    json_object_set_string_member(object, "mode", mode);
    json_object_set_string_member(object, "app", name);
    for (; fields && *fields; fields += 2)
        json_object_set_string_member(object, fields[0], fields[1]);
    json_object_set_member(object, "options", json_gvariant_serialize(options));
    if (apps) {
        JsonArray *list = json_array_new();
        for (; *apps; apps++)
            json_array_add_string_element(list, *apps);
        json_object_set_array_member(object, "apps", list);
    }
    g_autoptr(JsonNode) root = json_node_init_object(json_node_alloc(), object);
    g_autofree char *text = json_to_string(root, FALSE);

    g_autoptr(GError) error = NULL;
    Request *request = g_new0(Request, 1);
    request->invocation = invocation;
    request->window = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE | G_SUBPROCESS_FLAGS_STDOUT_PIPE, &error, WINDOW, "portal", NULL);
    if (!request->window) {
        g_printerr("окно: %s\n", error->message);
        answer(request, FAILED, nothing());
        g_free(request);
        return;
    }
    request->filters = g_variant_lookup_value(options, "filters", G_VARIANT_TYPE("a(sa(us))"));
    request->filter = g_variant_lookup_value(options, "current_filter", G_VARIANT_TYPE("(sa(us))"));
    request->object = g_dbus_connection_register_object(bus, handle, g_dbus_node_info_lookup_interface(node, PORTAL "Request"), &request_table, request, NULL, NULL);
    g_subprocess_communicate_utf8_async(request->window, text, NULL, on_answer, request);
}

static void file_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                      GDBusMethodInvocation *invocation, gpointer data) {
    const char *handle, *app, *title;
    g_autoptr(GVariant) options = NULL;
    g_variant_get(values, "(&o&s&s&s@a{sv})", &handle, &app, NULL, &title, &options);
    show(invocation, handle, !strcmp(method, "OpenFile") ? "open" : !strcmp(method, "SaveFile") ? "save" : "files", app, options,
         (const char *const[]){"title", title, NULL}, NULL);
}

static void app_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                     GDBusMethodInvocation *invocation, gpointer data) {
    // Список программ мог пополниться, пока окно открыто. Окно показывает все программы и без этого.
    if (!strcmp(method, "UpdateChoices")) {
        g_dbus_method_invocation_return_value(invocation, NULL);
        return;
    }
    const char *handle, *app;
    g_autofree const char **choices = NULL;
    g_autoptr(GVariant) options = NULL;
    g_variant_get(values, "(&o&s&s^a&s@a{sv})", &handle, &app, NULL, &choices, &options);
    show(invocation, handle, "app", app, options, NULL, choices);
}

static void access_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                        GDBusMethodInvocation *invocation, gpointer data) {
    const char *handle, *app, *title, *subtitle, *body;
    g_autoptr(GVariant) options = NULL;
    g_variant_get(values, "(&o&s&s&s&s&s@a{sv})", &handle, &app, NULL, &title, &subtitle, &body, &options);
    show(invocation, handle, "access", app, options, (const char *const[]){"title", title, "subtitle", subtitle, "body", body, NULL}, NULL);
}

// Тема. Файл пишет ams-theme --apply, его вызывает панель. В нём две строки: «scheme=light» и «accent=#7fc8ff».

static guint scheme = 1;  // 1 тёмная, 2 светлая
static guint accent = 0x7fc8ff;

static GVariant *scheme_value(void) {
    return g_variant_new_uint32(scheme);
}

static GVariant *accent_value(void) {
    return g_variant_new("(ddd)", (accent >> 16 & 255) / 255.0, (accent >> 8 & 255) / 255.0, (accent & 255) / 255.0);
}

static void load_theme(const char *file) {
    g_autofree char *text = NULL;
    scheme = 1;
    accent = 0x7fc8ff;
    if (!g_file_get_contents(file, &text, NULL, NULL))
        return;
    g_auto(GStrv) lines = g_strsplit(text, "\n", -1);
    for (char **line = lines; *line; line++) {
        unsigned color;
        if (!strcmp(*line, "scheme=light"))
            scheme = 2;
        else if (sscanf(*line, "accent=#%6x", &color) == 1)
            accent = color;
    }
}

static void tell(const char *key, GVariant *value) {
    g_dbus_connection_emit_signal(bus, NULL, PATH, PORTAL "Settings", "SettingChanged", g_variant_new("(ssv)", APPEARANCE, key, value), NULL);
}

static void on_theme(GFileMonitor *monitor, GFile *file, GFile *other, GFileMonitorEvent event, gpointer data) {
    guint old_scheme = scheme, old_accent = accent;
    load_theme(data);
    if (scheme != old_scheme)
        tell("color-scheme", scheme_value());
    if (accent != old_accent)
        tell("accent-color", accent_value());
}

static gboolean wanted(const char *const *namespaces) {
    if (!*namespaces)
        return TRUE;
    for (; *namespaces; namespaces++) {
        size_t size = strlen(*namespaces);
        if (!size || !strcmp(*namespaces, APPEARANCE) || (g_str_has_suffix(*namespaces, ".*") && !strncmp(*namespaces, APPEARANCE, size - 1)))
            return TRUE;
    }
    return FALSE;
}

static void settings_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                          GDBusMethodInvocation *invocation, gpointer data) {
    if (!strcmp(method, "ReadAll")) {
        g_autofree const char **namespaces = NULL;
        g_variant_get(values, "(^a&s)", &namespaces);
        GVariantBuilder all;
        g_variant_builder_init(&all, G_VARIANT_TYPE("a{sa{sv}}"));
        if (wanted(namespaces)) {
            GVariantBuilder keys;
            g_variant_builder_init(&keys, G_VARIANT_TYPE_VARDICT);
            g_variant_builder_add(&keys, "{sv}", "color-scheme", scheme_value());
            g_variant_builder_add(&keys, "{sv}", "accent-color", accent_value());
            g_variant_builder_add(&keys, "{sv}", "contrast", g_variant_new_uint32(0));
            g_variant_builder_add(&all, "{sa{sv}}", APPEARANCE, &keys);
        }
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(a{sa{sv}})", &all));
        return;
    }
    const char *space, *key;
    g_variant_get(values, "(&s&s)", &space, &key);
    GVariant *value = strcmp(space, APPEARANCE)       ? NULL
                      : !strcmp(key, "color-scheme") ? scheme_value()
                      : !strcmp(key, "accent-color") ? accent_value()
                      : !strcmp(key, "contrast")     ? g_variant_new_uint32(0)
                                                     : NULL;
    if (value)
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(v)", value));
    else
        g_dbus_method_invocation_return_error(invocation, g_quark_from_static_string("ams-portal"), 0, "Такой настройки нет");
}

static GVariant *get_property(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *property, GError **error, gpointer data) {
    return strcmp(property, "version") ? nothing() : g_variant_new_uint32(1);
}

// Уведомления. Ключ таблицы это имя программы и её номер уведомления, значение то, что знает о нём панель.

typedef struct {
    guint32 id;
    char *app, *name;
    GVariant *data;
} Note;

static GHashTable *notes;

static void note_free(gpointer data) {
    Note *note = data;
    g_free(note->app);
    g_free(note->name);
    g_variant_unref(note->data);
    g_free(note);
}

static GVariant *notifications(const char *method, GVariant *values, const char *type) {
    g_autoptr(GError) error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", method,
                                                  values, type ? G_VARIANT_TYPE(type) : NULL, G_DBUS_CALL_FLAGS_NONE, 3000, NULL, &error);
    if (!reply)
        g_printerr("%s: %s\n", method, error->message);
    return reply;
}

// Номер кнопки в уведомлении: default или 0, 1, 2. По нему потом находим действие.
static void add_note(const char *app, const char *name, GVariant *data) {
    g_autofree char *key = g_strconcat(app, "\n", name, NULL), *title = app_name(app);
    const char *summary = "", *body = "", *priority = "normal", *action;
    g_variant_lookup(data, "title", "&s", &summary);
    g_variant_lookup(data, "body", "&s", &body);
    g_variant_lookup(data, "priority", "&s", &priority);
    Note *old = g_hash_table_lookup(notes, key);

    GVariantBuilder actions, hints;
    g_variant_builder_init(&actions, G_VARIANT_TYPE_STRING_ARRAY);
    // Щелчок по самому уведомлению открывает программу, даже если своего действия у неё нет.
    g_variant_builder_add(&actions, "s", "default");
    g_variant_builder_add(&actions, "s", "Открыть");
    g_autoptr(GVariant) buttons = g_variant_lookup_value(data, "buttons", G_VARIANT_TYPE("aa{sv}"));
    for (gsize i = 0; buttons && i < g_variant_n_children(buttons); i++) {
        g_autoptr(GVariant) button = g_variant_get_child_value(buttons, i);
        const char *label;
        if (!g_variant_lookup(button, "label", "&s", &label) || !g_variant_lookup(button, "action", "&s", &action))
            continue;
        g_autofree char *number = g_strdup_printf("%zu", i);
        g_variant_builder_add(&actions, "s", number);
        g_variant_builder_add(&actions, "s", label);
    }
    g_variant_builder_init(&hints, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&hints, "{sv}", "desktop-entry", g_variant_new_string(app));
    g_variant_builder_add(&hints, "{sv}", "urgency", g_variant_new_byte(!strcmp(priority, "urgent") ? 2 : !strcmp(priority, "low") ? 0 : 1));
    g_autoptr(GVariant) reply = notifications("Notify", g_variant_new("(susssasa{sv}i)", title, old ? old->id : 0u, app, summary, body, &actions, &hints, -1), "(u)");
    if (!reply)
        return;
    Note *note = g_new0(Note, 1);
    g_variant_get(reply, "(u)", &note->id);
    note->app = g_strdup(app);
    note->name = g_strdup(name);
    note->data = g_variant_ref(data);
    g_hash_table_replace(notes, g_steal_pointer(&key), note);
}

static void note_call(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *method, GVariant *values,
                      GDBusMethodInvocation *invocation, gpointer data) {
    const char *app, *name;
    if (!strcmp(method, "AddNotification")) {
        g_autoptr(GVariant) note = NULL;
        g_variant_get(values, "(&s&s@a{sv})", &app, &name, &note);
        add_note(app, name, note);
    } else {
        g_variant_get(values, "(&s&s)", &app, &name);
        g_autofree char *key = g_strconcat(app, "\n", name, NULL);
        Note *note = g_hash_table_lookup(notes, key);
        if (note) {
            g_autoptr(GVariant) reply = notifications("CloseNotification", g_variant_new("(u)", note->id), NULL);
            g_hash_table_remove(notes, key);
        }
    }
    g_dbus_method_invocation_return_value(invocation, NULL);
}

static void invoke(Note *note, const char *number) {
    g_autoptr(GVariant) buttons = g_variant_lookup_value(note->data, "buttons", G_VARIANT_TYPE("aa{sv}")), target = NULL;
    const char *action = NULL;
    if (!strcmp(number, "default")) {
        g_variant_lookup(note->data, "default-action", "&s", &action);
        target = g_variant_lookup_value(note->data, "default-action-target", NULL);
    } else if (buttons && g_ascii_strtoull(number, NULL, 10) < g_variant_n_children(buttons)) {
        g_autoptr(GVariant) button = g_variant_get_child_value(buttons, g_ascii_strtoull(number, NULL, 10));
        g_variant_lookup(button, "action", "&s", &action);
        target = g_variant_lookup_value(button, "target", NULL);
        // Строка живёт внутри note->data, button её не копирует.
    }
    g_autofree char *file = g_strconcat(note->app, ".desktop", NULL);
    g_autoptr(GDesktopAppInfo) app = g_desktop_app_info_new(file);
    if (!action) {
        if (app)
            g_app_info_launch(G_APP_INFO(app), NULL, NULL, NULL);
        return;
    }
    GVariantBuilder values, platform;
    g_variant_builder_init(&platform, G_VARIANT_TYPE_VARDICT);
    if (g_str_has_prefix(action, "app.") && app && g_desktop_app_info_get_boolean(app, "DBusActivatable")) {
        g_variant_builder_init(&values, G_VARIANT_TYPE("av"));
        if (target)
            g_variant_builder_add(&values, "v", target);
        g_autofree char *object = g_strdelimit(g_strdelimit(g_strconcat("/", note->app, NULL), ".", '/'), "-", '_');
        g_dbus_connection_call(bus, note->app, object, "org.freedesktop.Application", "ActivateAction",
                               g_variant_new("(sava{sv})", action + 4, &values, &platform), NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL, NULL);
        return;
    }
    g_variant_builder_init(&values, G_VARIANT_TYPE("av"));
    if (target)
        g_variant_builder_add(&values, "v", target);
    g_variant_builder_add(&values, "v", g_variant_builder_end(&platform));
    g_dbus_connection_emit_signal(bus, NULL, PATH, PORTAL "Notification", "ActionInvoked", g_variant_new("(sssav)", note->app, note->name, action, &values), NULL);
}

static void on_note(GDBusConnection *connection, const char *sender, const char *path, const char *interface, const char *signal, GVariant *values, gpointer data) {
    guint32 id;
    const char *number = NULL;
    if (!strcmp(signal, "ActionInvoked"))
        g_variant_get(values, "(u&s)", &id, &number);
    else if (!strcmp(signal, "NotificationClosed"))
        g_variant_get(values, "(uu)", &id, NULL);
    else
        return;
    GHashTableIter iterator;
    gpointer value;
    g_hash_table_iter_init(&iterator, notes);
    while (g_hash_table_iter_next(&iterator, NULL, &value)) {
        Note *note = value;
        if (note->id != id)
            continue;
        if (number)
            invoke(note, number);
        else
            g_hash_table_iter_remove(&iterator);
        return;
    }
}

static void on_bus(GDBusConnection *connection, const char *name, gpointer data) {
    bus = connection;
    static const struct { const char *name; GDBusInterfaceVTable table; } parts[] = {
        {PORTAL "FileChooser", {.method_call = file_call}},
        {PORTAL "AppChooser", {.method_call = app_call}},
        {PORTAL "Access", {.method_call = access_call}},
        {PORTAL "Settings", {.method_call = settings_call, .get_property = get_property}},
        {PORTAL "Notification", {.method_call = note_call, .get_property = get_property}},
    };
    for (gsize i = 0; i < G_N_ELEMENTS(parts); i++) {
        g_autoptr(GError) error = NULL;
        if (!g_dbus_connection_register_object(bus, PATH, g_dbus_node_info_lookup_interface(node, parts[i].name), &parts[i].table, NULL, NULL, &error))
            g_error("%s: %s", parts[i].name, error->message);
    }
    g_dbus_connection_signal_subscribe(bus, "org.freedesktop.Notifications", "org.freedesktop.Notifications", NULL, "/org/freedesktop/Notifications", NULL,
                                       G_DBUS_SIGNAL_FLAGS_NONE, on_note, NULL, NULL);
}

static void on_lost(GDBusConnection *connection, const char *name, gpointer data) {
    g_printerr("имя %s занято или шина закрылась\n", name);
    g_main_loop_quit(data);
}

int main(void) {
    g_autoptr(GError) error = NULL;
    node = g_dbus_node_info_new_for_xml(interfaces, &error);
    if (!node)
        g_error("%s", error->message);
    notes = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, note_free);

    // Тот же путь, что и у цветов niri: XDG_CONFIG_HOME здесь не действует.
    g_autofree char *folder = g_build_filename(g_get_home_dir(), ".config/ams/colors", NULL), *theme = g_build_filename(folder, "portal", NULL);
    g_mkdir_with_parents(folder, 0755);
    load_theme(theme);
    g_autoptr(GFile) file = g_file_new_for_path(theme);
    g_autoptr(GFileMonitor) monitor = g_file_monitor_file(file, G_FILE_MONITOR_WATCH_MOVES, NULL, NULL);
    if (monitor)
        g_signal_connect(monitor, "changed", G_CALLBACK(on_theme), theme);

    g_autoptr(GMainLoop) loop = g_main_loop_new(NULL, FALSE);
    g_bus_own_name(G_BUS_TYPE_SESSION, NAME, G_BUS_NAME_OWNER_FLAGS_NONE, on_bus, NULL, on_lost, loop, NULL);
    g_main_loop_run(loop);
    return 1;
}
