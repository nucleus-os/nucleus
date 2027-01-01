#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.
#define _GNU_SOURCE
#include "LinuxSessionC.h"

#include <signal.h>
#include <spawn.h>
#include <sys/pidfd.h>
#include <sys/syscall.h>
#include <unistd.h>

int bitmeadow_session_pidfd_send_signal(int pidfd, int signal) {
  return (int)syscall(SYS_pidfd_send_signal, pidfd, signal, NULL, 0);
}

pid_t bitmeadow_session_pidfd_getpid(int pidfd) { return pidfd_getpid(pidfd); }

int bitmeadow_session_spawnattr_setcgroup(posix_spawnattr_t *attributes, int cgroup) {
  short flags = 0;
  int result = posix_spawnattr_getflags(attributes, &flags);
  if (result != 0) return result;
  result = posix_spawnattr_setcgroup_np(attributes, cgroup);
  if (result != 0) return result;
  return posix_spawnattr_setflags(attributes, flags | POSIX_SPAWN_SETCGROUP);
}

int bitmeadow_session_pidfd_spawnp(int *pidfd, const char *file,
                                 const posix_spawn_file_actions_t *actions,
                                 const posix_spawnattr_t *attributes,
                                 char *const arguments[],
                                 char *const environment[]) {
  return pidfd_spawnp(pidfd, file, actions, attributes, arguments, environment);
}
#endif  // defined(__linux__) && !defined(__ANDROID__)
