// Программы Flatpak для «Магазина» и первого входа. Работает от имени пользователя и меняет только его установку,
// ~/.local/share/flatpak. Ответы это строки с полями через табуляцию, последняя всегда «ok» или «error <причина>».
//   setup ФАЙЛ         подключить Flathub, если это ещё не делалось, и записать, где папка загрузок
//   refresh            загрузить свежий каталог Flathub
//   list               что установлено: app <ref> <коммит> <размер> <версия>
//   updates            для чего есть обновление: update <ref>
//   info REF           size <скачать> <на диске>, needs <среда>, perm <раздел> <ключ> <значение>
//   install REF        progress <процент>
//   update [REF]       без REF обновляется всё
//   remove REF [data]  вместе со средами, которые больше никому не нужны, а с data и с настройками программы
//   state              busy <ref> <процент>, если установкой занят кто-то ещё
//   open [АДРЕС]       открыть браузер по умолчанию, а без него его страницу в «Магазине»
//   browser            поставить браузер по умолчанию, один раз на пользователя
#include <errno.h>
#include <fcntl.h>
#include <gio/gdesktopappinfo.h>
#include <glib-unix.h>
#include <locale.h>
#include <stdio.h>
#include <string.h>
#include <sys/file.h>
#include <sys/statvfs.h>
#include <unistd.h>

#include <flatpak.h>

#define FLATHUB "flathub"
#define BROWSER_ID "com.brave.Browser"
#define BROWSER_REF "app/" BROWSER_ID "/x86_64/stable"
#define STUB "ams-browser.desktop"
// Столько места на диске остаётся нетронутым.
#define RESERVE (G_GUINT64_CONSTANT(512) << 20)

static GCancellable *cancel;
static int lock = -1;

// Ход одной транзакции. Доля операции в общем проценте зависит от того, сколько для неё скачивать.
typedef struct {
    const char *subject;
    gboolean quiet;
    gboolean probe;  // только посчитать, ничего не ставить
    guint64 all, done, now;
    guint64 download, installed;
    char *runtime;
    GKeyFile *metadata;
    char *problem;
} Work;

static char *local_path(const char *base, const char *name) {
    g_autofree char *folder = g_build_filename(base, "ams", NULL);
    g_mkdir_with_parents(folder, 0700);
    return g_build_filename(folder, name, NULL);
}

static char *stamp_path(const char *name) {
    return local_path(g_get_user_state_dir(), name);
}

static gboolean stop(gpointer data) {
    g_cancellable_cancel(cancel);
    return G_SOURCE_CONTINUE;
}

// Пока идёт установка, главный цикл стоит. Просьбы остановиться и кнопки уведомлений принимает отдельный поток.
static GMainContext *listener;

static gpointer listen_forever(gpointer data) {
    for (;;)
        g_main_context_iteration(listener, TRUE);
    return NULL;
}

static void listen_start(void) {
    listener = g_main_context_new();
    for (const int *number = (const int[]){SIGTERM, SIGINT, SIGHUP, 0}; *number; number++) {
        g_autoptr(GSource) source = g_unix_signal_source_new(*number);
        g_source_set_callback(source, stop, NULL, NULL);
        g_source_attach(source, listener);
    }
    g_thread_unref(g_thread_new("listener", listen_forever, NULL));
}

static char *explain(const GError *error) {
    if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED))
        return g_strdup("Отменено");
    if (error->domain == G_RESOLVER_ERROR || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_HOST_NOT_FOUND)
        || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_HOST_UNREACHABLE) || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_NETWORK_UNREACHABLE)
        || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CONNECTION_REFUSED) || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_TIMED_OUT)
        // Без сети flatpak говорит только, что программы в списке нет.
        || (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_REF_NOT_FOUND) && !g_network_monitor_get_network_available(g_network_monitor_get_default()))
        || strstr(error->message, "resolve host") || strstr(error->message, "connect to server"))
        return g_strdup("Нет связи с Flathub");
    if (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_OUT_OF_SPACE) || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_NO_SPACE))
        return g_strdup("На диске не хватает места");
    if (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_NOT_INSTALLED))
        return g_strdup("Программа не установлена");
    if (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_REMOTE_NOT_FOUND) || g_error_matches(error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND))
        return g_strdup("Flathub не подключён или такой программы там больше нет");
    if (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_REF_NOT_FOUND))
        return g_strdup("Flathub недоступен или такой программы там больше нет");
    if (g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_UNTRUSTED))
        return g_strdup("Подпись Flathub не сошлась, ничего не изменено");
    char *text = g_strdup(error->message);
    return g_strdelimit(text, "\n\t\r", ' ');
}

static int answer(GError *error) {
    if (!error) {
        puts("ok");
        return 0;
    }
    g_autofree char *text = explain(error);
    g_printerr("%s\n", error->message);
    printf("error %s\n", text);
    g_error_free(error);
    return 1;
}

static gboolean valid(const char *ref) {
    g_autoptr(FlatpakRef) parsed = flatpak_ref_parse(ref, NULL);
    return parsed != NULL;
}

// Одновременно ставит только один: «Магазин» или служба браузера. Второй ждёт. В файле замка видно, что происходит.
static char *lock_path(void) {
    return g_build_filename(g_get_user_runtime_dir(), "ams-flatpak.lock", NULL);
}

static void tell_state(const char *subject, int percent) {
    if (lock < 0)
        return;
    g_autofree char *text = g_strdup_printf("%s\t%d\n", subject, percent);
    if (ftruncate(lock, 0) || pwrite(lock, text, strlen(text), 0) < 0)
        g_printerr("замок: %s\n", strerror(errno));
}

static gboolean take_lock(GError **error) {
    g_autofree char *path = lock_path();
    lock = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    while (lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) < 0) {
        if (g_cancellable_set_error_if_cancelled(cancel, error))
            return FALSE;
        g_usleep(300000);
    }
    return TRUE;
}

static int state(void) {
    g_autofree char *path = lock_path();
    int file = open(path, O_RDONLY | O_CLOEXEC);
    char text[512];
    if (file >= 0 && flock(file, LOCK_SH | LOCK_NB) < 0) {
        ssize_t size = pread(file, text, sizeof text - 1, 0);
        if (size > 0)
            printf("busy\t%.*s", (int)size, text);
    }
    return answer(NULL);
}

static void tell(Work *work) {
    int percent = work->all ? (int)MIN(99, (work->done + work->now) * 100 / work->all) : 0;
    static int last = -1;
    if (percent == last)
        return;
    last = percent;
    tell_state(work->subject, percent);
    if (!work->quiet) {
        printf("progress %d\n", percent);
        fflush(stdout);
    }
}

static guint64 weight(FlatpakTransactionOperation *operation) {
    // Удаление и мелочь тоже занимают время, хотя скачивать нечего.
    return flatpak_transaction_operation_get_download_size(operation) + (G_GUINT64_CONSTANT(1) << 20);
}

static void on_progress(FlatpakTransactionProgress *progress, Work *work) {
    FlatpakTransactionOperation *operation = g_object_get_data(G_OBJECT(progress), "operation");
    work->now = weight(operation) * (guint64)flatpak_transaction_progress_get_progress(progress) / 100;
    tell(work);
}

static void on_operation(FlatpakTransaction *transaction, FlatpakTransactionOperation *operation, FlatpakTransactionProgress *progress, Work *work) {
    work->now = 0;
    flatpak_transaction_progress_set_update_frequency(progress, 500);
    g_object_set_data_full(G_OBJECT(progress), "operation", g_object_ref(operation), g_object_unref);
    g_signal_connect(progress, "changed", G_CALLBACK(on_progress), work);
}

static void on_done(FlatpakTransaction *transaction, FlatpakTransactionOperation *operation, const char *commit, int result, Work *work) {
    work->done += weight(operation);
    work->now = 0;
    tell(work);
}

static gboolean on_error(FlatpakTransaction *transaction, FlatpakTransactionOperation *operation, GError *error, int details, Work *work) {
    g_printerr("%s: %s\n", flatpak_transaction_operation_get_ref(operation), error->message);
    if (details & FLATPAK_TRANSACTION_ERROR_DETAILS_NON_FATAL)
        return TRUE;
    // При обновлении всего сразу беда одной программы не мешает остальным, но в ответе о ней сказано.
    if (!work->problem)
        work->problem = explain(error);
    return !strcmp(work->subject, "*") && !g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)
           && !g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_OUT_OF_SPACE);
}

static guint64 free_space(void) {
    struct statvfs disk;
    return statvfs(g_get_user_data_dir(), &disk) < 0 ? G_MAXUINT64 : (guint64)disk.f_bavail * disk.f_frsize;
}

static gboolean on_ready(FlatpakTransaction *transaction, Work *work) {
    GList *operations = flatpak_transaction_get_operations(transaction);
    for (GList *item = operations; item; item = item->next) {
        FlatpakTransactionOperation *operation = item->data;
        if (flatpak_transaction_operation_get_is_skipped(operation))
            continue;
        const char *ref = flatpak_transaction_operation_get_ref(operation);
        FlatpakTransactionOperationType type = flatpak_transaction_operation_get_operation_type(operation);
        work->all += weight(operation);
        if (type == FLATPAK_TRANSACTION_OPERATION_UNINSTALL)
            continue;
        work->download += flatpak_transaction_operation_get_download_size(operation);
        work->installed += flatpak_transaction_operation_get_installed_size(operation);
        if (!strcmp(ref, work->subject)) {
            GKeyFile *metadata = flatpak_transaction_operation_get_metadata(operation);
            if (metadata && !work->metadata)
                work->metadata = g_key_file_ref(metadata);
        }
    }
    g_list_free_full(operations, g_object_unref);
    if (work->probe)
        return FALSE;
    guint64 space = free_space();
    if (work->installed && space < work->installed + RESERVE) {
        g_autofree char *need = g_format_size(work->installed + RESERVE), *have = g_format_size(space);
        g_free(work->problem);
        work->problem = g_strdup_printf("На диске не хватает места: нужно %s, свободно %s", need, have);
        return FALSE;
    }
    tell(work);
    return TRUE;
}

static int choose_remote(FlatpakTransaction *transaction, const char *for_ref, const char *runtime, const char *const *remotes, Work *work) {
    return 0;
}

// Программа переехала под другое имя: ставится новая, старая удаляется, настройки остаются.
static gboolean on_moved(FlatpakTransaction *transaction, const char *remote, const char *ref, const char *reason, const char *rebased,
                         const char **previous, Work *work) {
    if (!rebased)
        return FALSE;
    g_autoptr(GError) error = NULL;
    if (flatpak_transaction_add_rebase_and_uninstall(transaction, remote, rebased, ref, NULL, previous, &error))
        return TRUE;
    g_printerr("%s: %s\n", ref, error->message);
    return FALSE;
}

static FlatpakTransaction *begin(FlatpakInstallation *installation, Work *work, GError **error) {
    FlatpakTransaction *transaction = flatpak_transaction_new_for_installation(installation, cancel, error);
    if (!transaction)
        return NULL;
    flatpak_transaction_set_no_interaction(transaction, TRUE);
    // Среды, которые администратор поставил для всех, второй раз не нужны.
    flatpak_transaction_add_default_dependency_sources(transaction);
    g_signal_connect(transaction, "ready", G_CALLBACK(on_ready), work);
    g_signal_connect(transaction, "new-operation", G_CALLBACK(on_operation), work);
    g_signal_connect(transaction, "operation-done", G_CALLBACK(on_done), work);
    g_signal_connect(transaction, "operation-error", G_CALLBACK(on_error), work);
    g_signal_connect(transaction, "choose-remote-for-ref", G_CALLBACK(choose_remote), work);
    g_signal_connect(transaction, "end-of-lifed-with-rebase", G_CALLBACK(on_moved), work);
    return transaction;
}

static gboolean run(FlatpakTransaction *transaction, Work *work, GError **error) {
    g_autoptr(GError) problem = NULL;
    gboolean fine = flatpak_transaction_run(transaction, cancel, &problem);
    if (fine && !work->problem)
        return TRUE;
    if (work->problem && !(problem && g_error_matches(problem, G_IO_ERROR, G_IO_ERROR_CANCELLED)))
        g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_FAILED, work->problem);
    else
        g_propagate_error(error, g_steal_pointer(&problem));
    return FALSE;
}

static void clear(Work *work) {
    g_free(work->problem);
    g_free(work->runtime);
    if (work->metadata)
        g_key_file_unref(work->metadata);
}

static FlatpakInstalledRef *find(FlatpakInstallation *installation, const char *ref) {
    g_autoptr(FlatpakRef) parsed = flatpak_ref_parse(ref, NULL);
    return parsed ? flatpak_installation_get_installed_ref(installation, flatpak_ref_get_kind(parsed), flatpak_ref_get_name(parsed),
                                                           flatpak_ref_get_arch(parsed), flatpak_ref_get_branch(parsed), NULL, NULL)
                  : NULL;
}

static gboolean install(FlatpakInstallation *installation, const char *ref, gboolean quiet, GError **error) {
    Work work = {.subject = ref, .quiet = quiet};
    if (!take_lock(error))
        return FALSE;
    tell_state(ref, 0);
    g_autoptr(FlatpakTransaction) transaction = begin(installation, &work, error);
    gboolean fine = transaction && flatpak_transaction_add_install(transaction, FLATHUB, ref, NULL, error) && run(transaction, &work, error);
    clear(&work);
    return fine;
}

static gboolean update(FlatpakInstallation *installation, const char *ref, GError **error) {
    Work work = {.subject = ref ? ref : "*"};
    if (!take_lock(error))
        return FALSE;
    tell_state(work.subject, 0);
    g_autoptr(FlatpakTransaction) transaction = begin(installation, &work, error);
    if (!transaction)
        return FALSE;
    flatpak_transaction_set_include_unused_uninstall_ops(transaction, TRUE);
    gboolean fine = TRUE;
    if (ref)
        fine = flatpak_transaction_add_update(transaction, ref, NULL, NULL, error);
    else {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(installation, cancel, error);
        fine = refs != NULL;
        for (guint i = 0; fine && i < refs->len; i++) {
            g_autofree char *name = flatpak_ref_format_ref(refs->pdata[i]);
            fine = flatpak_transaction_add_update(transaction, name, NULL, NULL, error);
        }
    }
    fine = fine && (flatpak_transaction_is_empty(transaction) || run(transaction, &work, error));
    clear(&work);
    return fine;
}

static gboolean run_quietly(const char *const *command, GError **error) {
    int status;
    return g_spawn_sync(NULL, (char **)command, NULL, G_SPAWN_SEARCH_PATH | G_SPAWN_STDOUT_TO_DEV_NULL, NULL, NULL, NULL, NULL, &status, error)
           && g_spawn_check_wait_status(status, error);
}

// Среды, которые больше никому не нужны. Поставленные человеком отдельно flatpak закрепляет и сюда не отдаёт.
static void remove_unused(FlatpakInstallation *installation) {
    g_autoptr(GPtrArray) refs = flatpak_installation_list_unused_refs(installation, NULL, NULL, NULL);
    if (!refs || !refs->len)
        return;
    Work work = {.subject = "*", .quiet = TRUE};
    g_autoptr(FlatpakTransaction) transaction = begin(installation, &work, NULL);
    for (guint i = 0; transaction && i < refs->len; i++) {
        g_autofree char *name = flatpak_ref_format_ref(refs->pdata[i]);
        flatpak_transaction_add_uninstall(transaction, name, NULL);
    }
    if (transaction)
        run(transaction, &work, NULL);
    clear(&work);
}

static gboolean remove_app(FlatpakInstallation *installation, const char *ref, gboolean data, GError **error) {
    Work work = {.subject = ref};
    if (!take_lock(error))
        return FALSE;
    tell_state(ref, 0);
    g_autoptr(FlatpakTransaction) transaction = begin(installation, &work, error);
    if (!transaction)
        return FALSE;
    gboolean fine = flatpak_transaction_add_uninstall(transaction, ref, error) && run(transaction, &work, error);
    clear(&work);
    if (fine)
        remove_unused(installation);
    if (!fine || !data)
        return fine;
    // Имя уже проверено flatpak_ref_parse: косой черты и «..» в нём быть не может.
    g_autoptr(FlatpakRef) parsed = flatpak_ref_parse(ref, NULL);
    const char *id = flatpak_ref_get_name(parsed);
    run_quietly((const char *const[]){"flatpak", "permission-reset", id, NULL}, NULL);
    g_autofree char *folder = g_build_filename(g_get_home_dir(), ".var", "app", id, NULL);
    return run_quietly((const char *const[]){"rm", "-rf", "--one-file-system", "--", folder, NULL}, error);
}

static void print_metadata(GKeyFile *metadata) {
    g_autofree char *runtime = g_key_file_get_string(metadata, "Application", "runtime", NULL);
    if (runtime)
        printf("needs\t%s\n", runtime);
    for (const char *const *group = (const char *const[]){"Context", "Session Bus Policy", "System Bus Policy", NULL}; *group; group++) {
        g_auto(GStrv) keys = g_key_file_get_keys(metadata, *group, NULL, NULL);
        for (char **key = keys; key && *key; key++) {
            g_autofree char *value = g_key_file_get_value(metadata, *group, *key, NULL);
            printf("perm\t%s\t%s\t%s\n", *group, *key, value);
        }
    }
}

static gboolean info(FlatpakInstallation *installation, const char *ref, GError **error) {
    g_autoptr(FlatpakInstalledRef) installed = find(installation, ref);
    if (installed) {
        printf("size\t0\t%" G_GUINT64_FORMAT "\n", flatpak_installed_ref_get_installed_size(installed));
        g_autoptr(GBytes) data = flatpak_installed_ref_load_metadata(installed, cancel, error);
        g_autoptr(GKeyFile) metadata = g_key_file_new();
        if (!data || !g_key_file_load_from_bytes(metadata, data, G_KEY_FILE_NONE, error))
            return FALSE;
        print_metadata(metadata);
        return TRUE;
    }
    Work work = {.subject = ref, .probe = TRUE};
    g_autoptr(FlatpakTransaction) transaction = begin(installation, &work, error);
    if (!transaction || !flatpak_transaction_add_install(transaction, FLATHUB, ref, NULL, error))
        return FALSE;
    // on_ready всегда отказывается, поэтому ABORTED здесь и есть удача.
    g_autoptr(GError) problem = NULL;
    flatpak_transaction_run(transaction, cancel, &problem);
    gboolean fine = work.metadata != NULL;
    if (fine) {
        printf("size\t%" G_GUINT64_FORMAT "\t%" G_GUINT64_FORMAT "\n", work.download, work.installed);
        print_metadata(work.metadata);
    } else if (problem)
        g_propagate_error(error, g_steal_pointer(&problem));
    else
        g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_FAILED, "Flathub не рассказал о программе");
    clear(&work);
    return fine;
}

static gboolean list(FlatpakInstallation *installation, GError **error) {
    g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs(installation, cancel, error);
    for (guint i = 0; refs && i < refs->len; i++) {
        FlatpakInstalledRef *ref = refs->pdata[i];
        const char *version = flatpak_installed_ref_get_appdata_version(ref);
        g_autofree char *name = flatpak_ref_format_ref(FLATPAK_REF(ref));
        printf("app\t%s\t%s\t%" G_GUINT64_FORMAT "\t%s\n", name, flatpak_ref_get_commit(FLATPAK_REF(ref)),
               flatpak_installed_ref_get_installed_size(ref), version ? version : "");
    }
    return refs != NULL;
}

static gboolean updates(FlatpakInstallation *installation, GError **error) {
    g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(installation, cancel, error);
    for (guint i = 0; refs && i < refs->len; i++) {
        g_autofree char *name = flatpak_ref_format_ref(refs->pdata[i]);
        printf("update\t%s\n", name);
    }
    return refs != NULL;
}

// Папки по-русски, как их создаёт человек. Без этого файла программа в песочнице не знает, где «Загрузки».
static gboolean write_folders(GError **error) {
    static const struct { const char *key, *names[4]; } folders[] = {
        {"DOWNLOAD", {"Загрузки", "Downloads"}},
        {"DOCUMENTS", {"Документы", "Documents"}},
        {"PICTURES", {"Картинки", "Изображения", "Pictures"}},
        {"MUSIC", {"Музыка", "Music"}},
        {"VIDEOS", {"Видео", "Videos"}},
    };
    g_autofree char *file = g_build_filename(g_get_user_config_dir(), "user-dirs.dirs", NULL);
    if (g_file_test(file, G_FILE_TEST_EXISTS))
        return TRUE;
    g_autoptr(GString) text = g_string_new("# Папки пользователя, файл читают программы. Создан AMS при первом входе, его можно менять.\n");
    for (gsize i = 0; i < G_N_ELEMENTS(folders); i++) {
        const char *name = NULL;
        for (const char *const *next = folders[i].names; *next && !name; next++) {
            g_autofree char *path = g_build_filename(g_get_home_dir(), *next, NULL);
            if (g_file_test(path, G_FILE_TEST_IS_DIR))
                name = *next;
        }
        if (!name && i == 0) {
            name = folders[i].names[0];
            g_autofree char *path = g_build_filename(g_get_home_dir(), name, NULL);
            if (g_mkdir(path, 0755) < 0) {
                g_set_error(error, G_FILE_ERROR, g_file_error_from_errno(errno), "%s: %s", path, g_strerror(errno));
                return FALSE;
            }
        }
        if (name)
            g_string_append_printf(text, "XDG_%s_DIR=\"$HOME/%s\"\n", folders[i].key, name);
    }
    g_mkdir_with_parents(g_get_user_config_dir(), 0700);
    return g_file_set_contents(file, text->str, -1, error);
}

// Сама AMS говорит по-русски без LANG, а программам Flatpak он нужен, иначе они английские. Чужие настройки не трогаем.
static gboolean write_language(FlatpakInstallation *installation, GError **error) {
    const char *now = g_getenv("LANG");
    if (now && *now && !g_str_has_prefix(now, "C.") && !g_str_equal(now, "C") && !g_str_equal(now, "POSIX"))
        return TRUE;
    g_autofree char *extra = flatpak_installation_get_config(installation, "extra-languages", cancel, NULL);
    if ((!extra || !*extra) && !flatpak_installation_set_config_sync(installation, "extra-languages", "ru", cancel, error))
        return FALSE;
    g_autofree char *folder = g_build_filename(g_get_user_data_dir(), "flatpak", "overrides", NULL);
    g_autofree char *file = g_build_filename(folder, "global", NULL);
    if (g_file_test(file, G_FILE_TEST_EXISTS))
        return TRUE;
    g_mkdir_with_parents(folder, 0755);
    return g_file_set_contents(file, "[Environment]\nLANG=ru_RU.UTF-8\n", -1, error);
}

static gboolean setup(FlatpakInstallation *installation, const char *file, GError **error) {
    if (!write_folders(error))
        return FALSE;
    // Один раз: кто отключил Flathub, тот не получит его обратно.
    g_autofree char *stamp = stamp_path("flathub");
    if (g_file_test(stamp, G_FILE_TEST_EXISTS))
        return TRUE;
    g_autofree char *text = NULL;
    gsize size;
    if (!g_file_get_contents(file, &text, &size, error))
        return FALSE;
    g_autoptr(GBytes) data = g_bytes_new(text, size);
    g_autoptr(FlatpakRemote) remote = flatpak_remote_new_from_file(FLATHUB, data, error);
    return remote && flatpak_installation_add_remote(installation, remote, TRUE, cancel, error) && write_language(installation, error)
        && g_file_set_contents(stamp, "", 0, error);
}

// Браузер по умолчанию, кроме нашей заглушки.
static GAppInfo *browser_app(void) {
    GAppInfo *app = g_app_info_get_default_for_uri_scheme("https");
    if (app && !g_strcmp0(g_app_info_get_id(app), STUB))
        g_clear_object(&app);
    return app;
}

static int open_browser(char **addresses) {
    g_autoptr(GAppInfo) app = browser_app();
    if (!app) {
        execlp("ams-store", "ams-store", "flathub", BROWSER_ID, NULL);
        perror("ams-store");
        return 1;
    }
    GList *list = NULL;
    for (; *addresses; addresses++)
        list = g_list_append(list, *addresses);
    g_autoptr(GError) error = NULL;
    gboolean fine = g_app_info_launch_uris(app, list, NULL, &error);
    g_list_free(list);
    if (!fine)
        g_printerr("%s\n", error->message);
    return !fine;
}

// Уведомления службы браузера
typedef struct {
    GDBusConnection *bus;
    guint32 id;
    gboolean refused, open;
    GMainLoop *loop;
} Notice;

static guint32 notify(Notice *notice, const char *summary, const char *body, const char *action, const char *label, int timeout) {
    GVariantBuilder actions, hints;
    g_variant_builder_init(&actions, G_VARIANT_TYPE("as"));
    if (action) {
        g_variant_builder_add(&actions, "s", action);
        g_variant_builder_add(&actions, "s", label);
    }
    g_variant_builder_init(&hints, G_VARIANT_TYPE("a{sv}"));
    g_autoptr(GVariant) reply = !notice->bus ? NULL : g_dbus_connection_call_sync(
        notice->bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify",
        g_variant_new("(susssasa{sv}i)", "Магазин", 0u, "", summary, body, &actions, &hints, timeout),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, NULL);
    guint32 id = 0;
    if (reply)
        g_variant_get(reply, "(u)", &id);
    return id;
}

// Панель показывает уведомления, но в начале сеанса она сама ещё запускается.
static void wait_for_panel(Notice *notice) {
    for (int i = 0; notice->bus && i < 60 && !g_cancellable_is_cancelled(cancel); i++) {
        g_autoptr(GVariant) reply = g_dbus_connection_call_sync(notice->bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                                                                g_variant_new("(s)", "org.freedesktop.Notifications"), G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE,
                                                                5000, NULL, NULL);
        gboolean present = FALSE;
        if (reply)
            g_variant_get(reply, "(b)", &present);
        if (present)
            return;
        g_usleep(500000);
    }
}

static void drop(Notice *notice) {
    if (notice->id && notice->bus)
        g_dbus_connection_call_sync(notice->bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                                    "CloseNotification", g_variant_new("(u)", notice->id), NULL, G_DBUS_CALL_FLAGS_NONE, 5000, NULL, NULL);
    notice->id = 0;
}

static void on_action(GDBusConnection *bus, const char *sender, const char *path, const char *interface, const char *signal, GVariant *values, gpointer data) {
    Notice *notice = data;
    guint32 id;
    const char *action = NULL;
    if (!strcmp(signal, "ActionInvoked"))
        g_variant_get(values, "(u&s)", &id, &action);
    else
        g_variant_get(values, "(uu)", &id, NULL);
    if (!notice->id || id != notice->id)
        return;
    if (!g_strcmp0(action, "refuse")) {
        notice->refused = TRUE;
        g_cancellable_cancel(cancel);
    } else if (!g_strcmp0(action, "open"))
        notice->open = TRUE;
    GMainLoop *loop = g_atomic_pointer_get(&notice->loop);
    if (loop)
        g_main_loop_quit(loop);
}

static gboolean wake(gpointer data) {
    g_main_loop_quit(data);
    return G_SOURCE_CONTINUE;
}

static void on_network(GNetworkMonitor *monitor, gboolean available, GMainLoop *loop) {
    if (available)
        g_main_loop_quit(loop);
}

static void on_cancelled(GCancellable *cancellable, GMainLoop *loop) {
    g_main_loop_quit(loop);
}

// Ждёт столько секунд или пока не появится сеть.
static void rest(Notice *notice, guint seconds, gboolean network) {
    g_autoptr(GMainLoop) loop = g_main_loop_new(NULL, FALSE);
    GNetworkMonitor *monitor = g_network_monitor_get_default();
    guint timer = g_timeout_add_seconds(seconds, wake, loop);
    gulong change = network ? g_signal_connect(monitor, "network-changed", G_CALLBACK(on_network), loop) : 0;
    gulong stopped = g_signal_connect(cancel, "cancelled", G_CALLBACK(on_cancelled), loop);
    g_atomic_pointer_set(&notice->loop, loop);
    if (!g_cancellable_is_cancelled(cancel))
        g_main_loop_run(loop);
    g_atomic_pointer_set(&notice->loop, NULL);
    g_source_remove(timer);
    if (change)
        g_signal_handler_disconnect(monitor, change);
    g_signal_handler_disconnect(cancel, stopped);
}

static int browser(FlatpakInstallation *installation) {
    g_autofree char *stamp = stamp_path("browser");
    if (g_file_test(stamp, G_FILE_TEST_EXISTS))
        return answer(NULL);
    Notice notice = {.bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL)};
    g_main_context_push_thread_default(listener);
    if (notice.bus)
        g_dbus_connection_signal_subscribe(notice.bus, "org.freedesktop.Notifications", "org.freedesktop.Notifications", NULL,
                                           "/org/freedesktop/Notifications", NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_action, &notice, NULL);
    g_main_context_pop_thread_default(listener);
    wait_for_panel(&notice);
    g_autofree char *told = NULL;
    for (guint pause = 15;; pause = MIN(pause * 2, 1800)) {
        g_autoptr(GAppInfo) present = browser_app();
        if (present) {
            // Его уже поставили без нас.
            g_file_set_contents(stamp, "", 0, NULL);
            return answer(NULL);
        }
        g_autoptr(GError) error = NULL;
        if (g_network_monitor_get_network_available(g_network_monitor_get_default())) {
            if (!notice.id)
                notice.id = notify(&notice, "Ставится браузер Brave", "Он скачается с Flathub, это может занять несколько минут.", "refuse", "Не ставить", 0);
            if (install(installation, BROWSER_REF, TRUE, &error)) {
                g_file_set_contents(stamp, "", 0, NULL);
                drop(&notice);
                notice.id = notify(&notice, "Браузер Brave готов", "Открыть его можно в меню программ или сочетанием Win+B.", "open", "Открыть", 0);
                close(lock);
                lock = -1;
                rest(&notice, 600, FALSE);
                if (notice.open)
                    open_browser((char *[]){NULL});
                return answer(NULL);
            }
            close(lock);
            lock = -1;
            drop(&notice);
        } else
            g_set_error_literal(&error, G_IO_ERROR, G_IO_ERROR_NETWORK_UNREACHABLE, "нет сети");
        if (notice.refused) {
            g_file_set_contents(stamp, "", 0, NULL);
            g_cancellable_reset(cancel);
            remove_unused(installation);
            notify(&notice, "Brave не поставлен", "Если понадобится, он есть в Магазине, в разделе Flathub.", NULL, NULL, -1);
            return answer(NULL);
        }
        // Выход из сеанса: в следующий раз загрузка продолжится.
        if (g_cancellable_is_cancelled(cancel))
            return answer(g_steal_pointer(&error));
        g_autofree char *reason = explain(error);
        g_printerr("Brave: %s\n", error->message);
        // Об одной и той же беде говорим один раз за сеанс.
        if (g_strcmp0(reason, told)) {
            g_autofree char *body = g_strdup_printf("%s. Попробую ещё раз сам.", reason);
            notify(&notice, "Браузер Brave пока не поставлен", body, NULL, NULL, -1);
            g_free(told);
            told = g_steal_pointer(&reason);
        }
        rest(&notice, pause, TRUE);
    }
}

int main(int count, char **words) {
    setlocale(LC_ALL, "");
    g_setenv("GIO_USE_VFS", "local", TRUE);
    const char *command = count > 1 ? words[1] : "";
    const char *ref = count > 2 ? words[2] : NULL;
    if (!strcmp(command, "open"))
        return open_browser(words + 2);
    if (!strcmp(command, "state"))
        return state();
    // С GLib 2.90 GIO спрашивает о сети networkd и до его ответа считает, что её нет. Ядро отвечает сразу.
    g_setenv("GIO_USE_NETWORK_MONITOR", "netlink", TRUE);
    if (geteuid() == 0) {
        puts("error Программы Flatpak в AMS ставит пользователь, а не root");
        return 1;
    }

    cancel = g_cancellable_new();
    listen_start();
    g_autoptr(GError) error = NULL;
    g_autoptr(FlatpakInstallation) installation = flatpak_installation_new_user(cancel, &error);
    if (!installation)
        return answer(g_steal_pointer(&error));
    flatpak_installation_set_no_interaction(installation, TRUE);

    if (!strcmp(command, "setup") && ref)
        setup(installation, ref, &error);
    else if (!strcmp(command, "refresh"))
        flatpak_installation_update_appstream_sync(installation, FLATHUB, NULL, NULL, cancel, &error);
    else if (!strcmp(command, "list"))
        list(installation, &error);
    else if (!strcmp(command, "updates"))
        updates(installation, &error);
    else if (!strcmp(command, "update") && !ref)
        update(installation, NULL, &error);
    else if (!strcmp(command, "browser"))
        return browser(installation);
    else if (!ref || !valid(ref)) {
        puts("error Непонятная просьба");
        return 2;
    } else if (!strcmp(command, "info"))
        info(installation, ref, &error);
    else if (!strcmp(command, "install"))
        install(installation, ref, FALSE, &error);
    else if (!strcmp(command, "update"))
        update(installation, ref, &error);
    else if (!strcmp(command, "remove"))
        remove_app(installation, ref, count > 3 && !strcmp(words[3], "data"), &error);
    else {
        puts("error Непонятная просьба");
        return 2;
    }
    return answer(g_steal_pointer(&error));
}
