#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.
#ifndef NUCLEUS_LINUX_REACTOR_C_H
#define NUCLEUS_LINUX_REACTOR_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int nucleus_linux_reactor_create_event_fd(void);
int nucleus_linux_reactor_create_timer_fd(void);
int nucleus_linux_reactor_signal(int fd);
int nucleus_linux_reactor_drain_counter(int fd);
int nucleus_linux_reactor_program_timer(int fd, uint64_t nanoseconds,
                                        int enabled);
int nucleus_linux_reactor_create_pipe(int descriptors[2]);

// Whether the calling thread is the process's main thread.
int nucleus_linux_is_main_thread(void);

// Service libdispatch's main queue on the calling thread, which must be the
// main thread, until the process exits: wait on the queue's eventfd and drain
// the queue each time it signals. Returns only if waiting fails, with the
// negated errno.
int nucleus_linux_run_main_queue(void);

#ifdef __cplusplus
}
#endif

#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
