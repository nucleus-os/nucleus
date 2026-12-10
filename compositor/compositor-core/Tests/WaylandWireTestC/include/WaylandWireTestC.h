#ifndef WAYLAND_WIRE_TEST_C_H
#define WAYLAND_WIRE_TEST_C_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Sends the complete byte stream while attaching `fd_count` descriptors, in
// order, to its first byte. At most 28 descriptors, libwayland's limit per
// message. Returns 0 on success or a positive errno value on failure.
int swift_wayland_test_send_fds(
    int socket_fd, const void *bytes, size_t byte_count,
    const int *passed_fds, size_t fd_count);

#ifdef __cplusplus
}
#endif

#endif
