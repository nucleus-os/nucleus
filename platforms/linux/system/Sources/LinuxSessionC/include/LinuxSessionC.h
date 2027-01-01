#pragma once
#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.

#include <spawn.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

int bitmeadow_session_create_signal_fd(void);
int bitmeadow_session_consume_signal(int descriptor);
/// A descriptor that becomes readable when `pid` exits, or -1 with errno.
int bitmeadow_session_pidfd_open(pid_t pid);
/// Send `signal` to the process `pidfd` refers to; 0, or -1 with errno.
int bitmeadow_session_pidfd_send_signal(int pidfd, int signal);
/// The process ID `pidfd` refers to, or -1 with errno.
pid_t bitmeadow_session_pidfd_getpid(int pidfd);

/// Start the child in the cgroup `cgroup`, a directory descriptor, instead of
/// the caller's: `CLONE_INTO_CGROUP`, so it never runs anywhere else. Sets
/// the attribute's cgroup flag beside the flags already set.
int bitmeadow_session_spawnattr_setcgroup(posix_spawnattr_t *attributes, int cgroup);
/// `posix_spawnp` that returns a pidfd for the child instead of its process
/// ID; 0, or an error number.
int bitmeadow_session_pidfd_spawnp(int *pidfd, const char *file,
                                 const posix_spawn_file_actions_t *actions,
                                 const posix_spawnattr_t *attributes,
                                 char *const arguments[],
                                 char *const environment[]);

#ifdef __cplusplus
}
#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
