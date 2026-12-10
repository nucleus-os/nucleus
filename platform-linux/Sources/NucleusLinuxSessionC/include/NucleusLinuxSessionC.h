#pragma once
#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.

#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

int nucleus_session_create_signal_fd(void);
int nucleus_session_consume_signal(int descriptor);
/// A descriptor that becomes readable when `pid` exits, or -1 with errno.
int nucleus_session_pidfd_open(pid_t pid);

#ifdef __cplusplus
}
#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
