#define _GNU_SOURCE
#include "ThreadHoldC.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/wait.h>

// The kernel names the call a stopped thread sleeps in by its number, or -1
// for one stopped in its own code.
static int sleeps_in_ppoll(pid_t process, pid_t thread) {
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/task/%d/syscall", process, thread);
    FILE *file = fopen(path, "re");
    if (!file) return -errno;
    long number = -1;
    int read = fscanf(file, "%ld", &number);
    fclose(file);
    return read == 1 && number == SYS_ppoll;
}

int nucleus_hold_idle_thread(pid_t process, pid_t thread) {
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
    if (result == 0) result = sleeps_in_ppoll(process, thread);
    if (result != 1) nucleus_release_thread(thread);
    return result;
}

void nucleus_release_thread(pid_t thread) { ptrace(PTRACE_DETACH, thread, NULL, NULL); }
