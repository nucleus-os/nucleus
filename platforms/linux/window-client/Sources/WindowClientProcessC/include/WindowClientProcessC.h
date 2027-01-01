#pragma once
#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.

#ifdef __cplusplus
extern "C" {
#endif

int bitmeadow_window_client_create_exit_signal_fd(void);
int bitmeadow_window_client_consume_exit_signal(int fd);
int bitmeadow_window_client_create_render_wake_fd(void);
int bitmeadow_window_client_signal_render_wake(int fd);
int bitmeadow_window_client_consume_render_wake(int fd);

#ifdef __cplusplus
}
#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
