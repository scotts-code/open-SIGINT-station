// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Runs the SDRplay service check as a process of its own, so that a service
// whose answers crash the SDRplay library crashes that process and not the
// app. This part needs no SDRplay header.

#include "oss_sdrplay.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stddef.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>

extern char **environ;

static long long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

oss_check_result oss_run_check(const char *program, const char *argument, int timeout_ms) {
    if (!program || !program[0]) return OSS_CHECK_UNAVAILABLE;
    char *arguments[] = {(char *)program, (char *)argument, NULL};
    // Only the basics: a debugger's or Xcode's library settings are not for
    // this process.
    static const char *const kept[] = {"HOME=", "TMPDIR=", "USER=", "PATH="};
    char *environment[5] = {NULL};
    int count = 0;
    for (char **entry = environ; entry && *entry; entry++) {
        for (int i = 0; i < 4 && count < 4; i++) {
            if (strncmp(*entry, kept[i], strlen(kept[i])) == 0) environment[count++] = *entry;
        }
    }
    posix_spawn_file_actions_t files;
    if (posix_spawn_file_actions_init(&files) != 0) return OSS_CHECK_UNAVAILABLE;
    // The SDRplay library prints to the terminal.
    for (int fd = 0; fd < 3; fd++) posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0);
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
#ifdef __APPLE__
    // Nothing the app has open, such as the receiver or a recording, goes along.
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
    pid_t child = 0;
    int failed = posix_spawn(&child, program, &files, &attributes, arguments, environment);
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&files);
    if (failed) return OSS_CHECK_UNAVAILABLE;

    long long deadline = now_ms() + timeout_ms;
    int status = 0;
    for (;;) {
        pid_t ended = waitpid(child, &status, WNOHANG);
        if (ended == child) break;
        if (ended < 0 && errno != EINTR) return OSS_CHECK_FAILED;
        if (now_ms() >= deadline) {
            kill(child, SIGKILL);
            while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
            return OSS_CHECK_TIMED_OUT;
        }
        struct timespec pause = {0, 10000000};
        nanosleep(&pause, NULL);
    }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? OSS_CHECK_PASSED : OSS_CHECK_FAILED;
}
