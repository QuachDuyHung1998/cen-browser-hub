#include "Bridge.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <libproc.h>

extern char **environ;

static int local_peer(int fd) {
    uid_t uid;
    gid_t gid;
    return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid();
}

static int local_socket(const char *path, int server) {
    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    if (strlcpy(addr.sun_path, path, sizeof(addr.sun_path)) >= sizeof(addr.sun_path)) {
        errno = ENAMETOOLONG;
        return -1;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (server) {
        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 &&
            chmod(path, 0600) == 0 && listen(fd, 32) == 0) return fd;
    } else if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 && local_peer(fd)) {
        return fd;
    }
    int saved = errno;
    close(fd);
    errno = saved;
    return -1;
}
int cbh_listen(const char *path) { return local_socket(path, 1); }
int cbh_connect(const char *path) { return local_socket(path, 0); }
int cbh_accept(int listener) {
    int fd = accept(listener, NULL, NULL);
    if (fd < 0) return -1;
    if (!local_peer(fd)) { close(fd); errno = EACCES; return -1; }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct timeval timeout = {.tv_sec = 30};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    return fd;
}
int cbh_read_all(int fd, void *buf, size_t len) {
    char *p = buf;
    while (len) {
        ssize_t n = read(fd, p, len);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        p += n; len -= n;
    }
    return 0;
}
int cbh_write_all(int fd, const void *buf, size_t len) {
    const char *p = buf;
    while (len) {
        ssize_t n = write(fd, p, len);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        p += n; len -= n;
    }
    return 0;
}

// Chrome reads NUL-framed CDP messages on fd 3 and answers on fd 4.
int cbh_chrome_spawn(const char *path, char *const argv[], char *const envp[], pid_t *pid, int *to_child, int *from_child) {
    int inpipe[2], outpipe[2];
    if (pipe(inpipe) < 0) return errno;
    if (pipe(outpipe) < 0) {
        int err = errno;
        close(inpipe[0]); close(inpipe[1]);
        return err;
    }
    int rd = fcntl(inpipe[0], F_DUPFD_CLOEXEC, 10);
    int wr = fcntl(outpipe[1], F_DUPFD_CLOEXEC, 10);
    close(inpipe[0]); close(outpipe[1]);
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    int err = rd < 0 || wr < 0 ? EMFILE : 0;
    if (!err) err = posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    if (!err) err = posix_spawn_file_actions_adddup2(&actions, rd, 3);
    if (!err) err = posix_spawn_file_actions_adddup2(&actions, wr, 4);
    if (!err) err = posix_spawn(pid, path, &actions, &attr, argv, envp ? envp : environ);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    if (rd >= 0) close(rd);
    if (wr >= 0) close(wr);
    if (err) { close(inpipe[1]); close(outpipe[0]); }
    else { *to_child = inpipe[1]; *from_child = outpipe[0]; }
    return err;
}

int cbh_is_chrome_process(pid_t pid) {
    if (pid <= 0 || kill(pid, 0) != 0) return 0;
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) return 1;
    return strstr(path, "Chrome") != NULL || strstr(path, "Chromium") != NULL;
}
