#pragma once
#include <stddef.h>
#include <stdint.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/vfs.h>
#include <sys/uio.h>
#include <linux/magic.h>

#ifdef __cplusplus
extern "C" {
#endif

// One nonblocking syscall. Negative results are negated errno values.
// Receive transfers *count descriptors on success and none on failure.
// Send borrows the descriptors, including on partial success.
enum { WAYLAND_SOCKET_RIGHTS = 64 };
typedef struct { int32_t pid; uint32_t uid, gid; } WaylandPeer;
int wayland_socket_peer(int socket, WaylandPeer *peer);
int wayland_socket_accept(int listener);
int wayland_socket_lock(int fd);
int wayland_socket_receive(int socket, uint8_t *bytes, size_t size,
                           int *rights, size_t capacity, size_t *count);
int wayland_socket_send(int socket, const uint8_t *bytes, size_t size,
                        const int *rights, size_t count);

#ifdef __cplusplus
}
#endif
