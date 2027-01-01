#pragma once

#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

int bitmeadow_shell_pidfd_open(pid_t pid);
int bitmeadow_shell_pipe(int descriptors[2]);
int bitmeadow_shell_set_nonblocking(int descriptor);
// 0 while running, 1 after reap, or a negative errno. `exit_code` contains the
// normal process exit code or 128 + signal number for signal death.
int bitmeadow_shell_reap_nohang(pid_t pid, int32_t *exit_code);

#ifdef __cplusplus
}
#endif
