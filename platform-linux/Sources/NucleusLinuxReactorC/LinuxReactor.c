#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.
#define _GNU_SOURCE
#include "NucleusLinuxReactorC.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdint.h>
#include <sys/eventfd.h>
#include <sys/timerfd.h>
#include <time.h>
#include <unistd.h>

int nucleus_linux_reactor_create_event_fd(void) {
  int fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  return fd >= 0 ? fd : -errno;
}

int nucleus_linux_reactor_create_timer_fd(void) {
  int fd = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
  return fd >= 0 ? fd : -errno;
}

int nucleus_linux_reactor_signal(int fd) {
  uint64_t value = 1;
  ssize_t result;
  do {
    result = write(fd, &value, sizeof(value));
  } while (result < 0 && errno == EINTR);
  if (result == (ssize_t)sizeof(value) ||
      (result < 0 && errno == EAGAIN)) {
    return 0;
  }
  return result < 0 ? -errno : -EIO;
}

int nucleus_linux_reactor_drain_counter(int fd) {
  uint64_t value;
  ssize_t result;
  do {
    result = read(fd, &value, sizeof(value));
  } while (result < 0 && errno == EINTR);
  if (result == (ssize_t)sizeof(value)) {
    return 1;
  }
  if (result < 0 && errno == EAGAIN) {
    return 0;
  }
  return result < 0 ? -errno : -EIO;
}

int nucleus_linux_reactor_program_timer(int fd, uint64_t nanoseconds,
                                        int enabled) {
  struct itimerspec specification = {0};
  if (enabled) {
    if (nanoseconds == 0) {
      nanoseconds = 1;
    }
    uint64_t seconds = nanoseconds / 1000000000ULL;
    uint64_t remaining_nanoseconds = nanoseconds % 1000000000ULL;
    if (seconds > (uint64_t)INT64_MAX) {
      seconds = (uint64_t)INT64_MAX;
      remaining_nanoseconds = 999999999ULL;
    }
    specification.it_value.tv_sec = (time_t)seconds;
    specification.it_value.tv_nsec = (long)remaining_nanoseconds;
  }
  return timerfd_settime(fd, 0, &specification, NULL) == 0 ? 0 : -errno;
}

int nucleus_linux_reactor_create_pipe(int descriptors[2]) {
  return pipe2(descriptors, O_CLOEXEC | O_NONBLOCK) == 0 ? 0 : -errno;
}

// libdispatch's run-loop interface, through which CoreFoundation's run loop
// drives the main queue. On Linux the handle is an eventfd libdispatch writes
// when the queue gains work, and the callback drains the queue; it must run on
// the main thread, which libdispatch binds the queue to at startup.
extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *ignored);

int nucleus_linux_is_main_thread(void) { return gettid() == getpid(); }

int nucleus_linux_run_main_queue(void) {
  int handle = _dispatch_get_main_queue_handle_4CF();
  struct pollfd descriptor = {.fd = handle, .events = POLLIN};
  for (;;) {
    // Clear the signal before draining: work enqueued while the drain runs
    // signals again, so the next wait cannot miss it.
    while (nucleus_linux_reactor_drain_counter(handle) > 0) {
    }
    _dispatch_main_queue_callback_4CF(NULL);
    int result;
    do {
      result = poll(&descriptor, 1, -1);
    } while (result < 0 && errno == EINTR);
    if (result < 0) {
      return -errno;
    }
  }
}
#endif  // defined(__linux__) && !defined(__ANDROID__)
