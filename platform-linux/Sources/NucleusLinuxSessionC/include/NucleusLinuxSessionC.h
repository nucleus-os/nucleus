#pragma once
#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.

#ifdef __cplusplus
extern "C" {
#endif

int nucleus_session_create_signal_fd(void);
int nucleus_session_consume_signal(int descriptor);

#ifdef __cplusplus
}
#endif
#endif  // defined(__linux__) && !defined(__ANDROID__)
