#pragma once /* private render-server signal facade */

#ifdef __cplusplus
extern "C" {
#endif

/* Set the process's signal handling: SIGINT and SIGTERM arrive on the returned
 * descriptor, and SIGPIPE is ignored. */
int bitmeadow_compositor_create_exit_signal_fd(void);
int bitmeadow_compositor_consume_exit_signal(int fd);

#ifdef __cplusplus
}
#endif
