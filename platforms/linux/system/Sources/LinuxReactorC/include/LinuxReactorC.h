#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.
#ifndef LINUX_REACTOR_C_H
#define LINUX_REACTOR_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int bitmeadow_linux_reactor_create_event_fd(void);
int bitmeadow_linux_reactor_create_timer_fd(void);
int bitmeadow_linux_reactor_signal(int fd);
int bitmeadow_linux_reactor_drain_counter(int fd);
int bitmeadow_linux_reactor_program_timer(int fd, uint64_t nanoseconds,
                                        int enabled);
int bitmeadow_linux_reactor_create_pipe(int descriptors[2]);

// Whether the calling thread is the process's main thread.
int bitmeadow_linux_is_main_thread(void);

// The eventfd libdispatch signals when its main queue gains work. libdispatch
// owns it.
int bitmeadow_linux_main_queue_handle(void);

// Run what libdispatch's main queue holds on the calling thread, which must be
// the main thread.
void bitmeadow_linux_drain_main_queue(void);

#ifdef __cplusplus
}
#endif

#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
