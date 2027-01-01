#define _GNU_SOURCE
#include "ThreadHoldC.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/wait.h>

// The kernel names the call a stopped thread sleeps in by its number, or -1
// for one stopped in its own code, and lists the call's arguments.
static int sleeps_in_poll(pid_t process, pid_t thread) {
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/task/%d/syscall", process, thread);
    FILE *file = fopen(path, "re");
    if (!file) return -errno;
    long number = -1;
    unsigned long limit = 0;
    int read = fscanf(file, "%ld %*x %*x %lx", &number, &limit);
    fclose(file);
    if (read < 1) return 0;
#ifdef SYS_poll
    if (number == SYS_poll) return 1;
#endif
    // A poll that an earlier hold interrupted goes on under this number with
    // the arguments it had. Other calls do too, but none whose third is the
    // missing limit of such a poll.
    if (number == SYS_restart_syscall) return read == 2 && (int)limit == -1;
    return number == SYS_ppoll;
}

int bitmeadow_hold_idle_thread(pid_t process, pid_t thread) {
    if (ptrace(PTRACE_SEIZE, thread, NULL, NULL) != 0) return -errno;
    int result = 0;
    if (ptrace(PTRACE_INTERRUPT, thread, NULL, NULL) != 0) result = -errno;
    while (result == 0) {
        int status = 0;
        if (waitpid(thread, &status, __WALL) != thread) {
            if (errno == EINTR) continue;
            result = -errno;
        } else if (!WIFSTOPPED(status)) {
            return -ESRCH;
        } else if (status >> 16 == PTRACE_EVENT_STOP) {
            break;
        } else if (ptrace(PTRACE_CONT, thread, NULL, (void *)(long)WSTOPSIG(status)) != 0) {
            // It stopped for a signal of its own first, which it gets.
            result = -errno;
        }
    }
    if (result == 0) result = sleeps_in_poll(process, thread);
    if (result != 1) bitmeadow_release_thread(thread);
    return result;
}

void bitmeadow_release_thread(pid_t thread) { ptrace(PTRACE_DETACH, thread, NULL, NULL); }
