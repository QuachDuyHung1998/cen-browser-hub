#pragma once
#include <sys/types.h>
int cbh_listen(const char *path);
int cbh_connect(const char *path);
int cbh_accept(int listener);
int cbh_read_all(int fd, void *buf, size_t len);
int cbh_write_all(int fd, const void *buf, size_t len);
int cbh_chrome_spawn(const char *path, char *const argv[], char *const envp[], pid_t *pid, int *to_child, int *from_child);
int cbh_is_chrome_process(pid_t pid);
