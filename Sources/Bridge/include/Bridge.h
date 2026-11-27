#pragma once
#include <sys/types.h>
int cp_listen(const char *path);
int cp_connect(const char *path);
int cp_accept(int listener);
int cp_read_all(int fd, void *buf, size_t len);
int cp_write_all(int fd, const void *buf, size_t len);
int cp_chrome_spawn(const char *path, char *const argv[], char *const envp[], pid_t *pid, int *to_child, int *from_child);
int cp_is_chrome_process(pid_t pid);
