// Решает, можно ли выполнить просьбу «Магазина», и передаёт её сценарию store. Дальше этой программы попадают
// только три команды и имя из безопасных знаков.
// systemd запускает программу на каждое соединение с /run/ams-store.sock. Она читает одну строку:
//   refresh | install <программа> | remove <программа> | update
// update запускает обновление системы, его ход панель читает из /run/ams-update.state.
// Ответ: сколько угодно строк «progress <текст>», затем «ok» или «error <текст>».
#define _GNU_SOURCE  // struct ucred
#include <grp.h>
#include <pwd.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <systemd/sd-login.h>

static int refuse(const char *text) {
    printf("error %s\n", text);
    return 0;
}

static bool is_admin(uid_t uid) {
    const struct passwd *user = getpwuid(uid);
    if (!user)
        return false;
    gid_t groups[256];
    int count = 256;
    if (getgrouplist(user->pw_name, user->pw_gid, groups, &count) < 0)
        return false;
    const struct group *wheel = getgrnam("wheel");
    for (int i = 0; wheel && i < count; i++)
        if (groups[i] == wheel->gr_gid)
            return true;
    return false;
}

static bool is_name(const char *s) {
    size_t length = strspn(s, "abcdefghijklmnopqrstuvwxyz0123456789-");
    return length > 0 && length <= 64 && s[length] == 0 && s[0] != '-';
}

int main(void) {
    // Окно работает под user@.service, а не в самом сеансе, поэтому спрашиваем о пользователе, а не о процессе.
    struct ucred peer;
    socklen_t size = sizeof peer;
    if (getsockopt(STDIN_FILENO, SOL_SOCKET, SO_PEERCRED, &peer, &size) < 0)
        return refuse("Служба не узнала, кто просит");
    if (sd_uid_is_on_seat(peer.uid, 1, "seat0") <= 0) {
        fprintf(stderr, "отказ: пользователь %u не за компьютером\n", peer.uid);
        return refuse("Это может только тот, кто вошёл за этим компьютером");
    }
    if (!is_admin(peer.uid)) {
        fprintf(stderr, "отказ: пользователь %u не администратор\n", peer.uid);
        return refuse("Программы ставит и удаляет только администратор (группа wheel)");
    }

    // Молчащее соединение не занимает место вечно.
    alarm(10);
    char line[128];
    if (!fgets(line, sizeof line, stdin))
        return refuse("Пустая просьба");
    alarm(0);
    char *end = strchr(line, '\n');
    if (!end)
        return refuse("Непонятная просьба");
    *end = 0;

    char *name = strchr(line, ' ');
    if (name)
        *name++ = 0;
    bool known = name ? (!strcmp(line, "install") || !strcmp(line, "remove")) && is_name(name) : !strcmp(line, "refresh") || !strcmp(line, "update");
    if (!known)
        return refuse("Непонятная просьба");
    fprintf(stderr, "%s %s по просьбе пользователя %u\n", line, name ? name : "", peer.uid);
    if (!strcmp(line, "update")) {
        // Отдельная служба: обновление закончится, даже если панель или эта служба перезапустятся.
        fflush(stdout);
        execl("/usr/bin/bash", "bash", "-c",
              "systemctl start --no-block ams-update.service && echo ok || echo 'error Обновление не запустилось'", (char *)NULL);
        return refuse("Служба обновления повреждена");
    }
    execl("/usr/lib/ams-store/store", "store", line, name, (char *)NULL);
    return refuse("Служба магазина повреждена");
}
